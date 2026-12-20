-- ==== alone: schema supabase/schemas/900_better_supabase_182_ai_evals.sql
-- better-supabase module: ai-evals
-- @bsb-block ai-evals@3 managed
-- @bsb-hash sha256:567579b963e8f164a3a06805221cd9318244924a56da16165ea1a4ccde128dfb
-- Evaluation datasets of inputs and expected outputs (imported or taken from rated ai-chat replies), runs against a prompt version and model, a score per scorer and item, and a regression compare between two runs. A judge is calibrated against human labels, and a monitor scores a sample of finished ai-chat runs. Only the service role reads and writes them.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Evaluation datasets and runs. A dataset holds items (an input and, when
-- known, the expected output); a run replays the items against one prompt
-- version and model and keeps a score per scorer for each item. Inputs and
-- outputs can hold user content, so only the service role reads and writes
-- them.
create table "better_supabase"."eval_datasets" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid,
  "name" text not null constraint bsb_eval_datasets_name_check check ("name" ~ '^[a-z0-9][a-z0-9_.:/-]{0,127}$'),
  "description" text constraint bsb_eval_datasets_description_check check (length("description") <= 2000),
  "created_at" timestamptz not null default now()
);
create unique index "bsb_eval_datasets_key" on "better_supabase"."eval_datasets" ((coalesce("tenant_id"::text, '')), "name");
alter table "better_supabase"."eval_datasets" enable row level security;
revoke all on "better_supabase"."eval_datasets" from public, anon, authenticated;
grant all on "better_supabase"."eval_datasets" to service_role;

create table "better_supabase"."eval_items" (
  "id" uuid primary key default gen_random_uuid(),
  "dataset_id" uuid not null references "better_supabase"."eval_datasets" ("id") on delete cascade,
  "input" jsonb not null,
  "expected" jsonb,
  "metadata" jsonb not null default '{}'::jsonb constraint bsb_eval_items_metadata_check check (jsonb_typeof("metadata") = 'object'),
  "source_chat_id" text,
  "source_message_id" text,
  "split" text not null default 'main' constraint bsb_eval_items_split_check check ("split" in ('main', 'holdout')),
  "created_at" timestamptz not null default now()
);
create index "eval_items_dataset_idx" on "better_supabase"."eval_items" ("dataset_id", "id");
create unique index "bsb_eval_items_source_key" on "better_supabase"."eval_items" ("dataset_id", "source_chat_id", "source_message_id") where "source_chat_id" is not null;
alter table "better_supabase"."eval_items" enable row level security;
revoke all on "better_supabase"."eval_items" from public, anon, authenticated;
grant all on "better_supabase"."eval_items" to service_role;

create table "better_supabase"."eval_runs" (
  "id" uuid primary key default gen_random_uuid(),
  "dataset_id" uuid not null references "better_supabase"."eval_datasets" ("id") on delete cascade,
  "tenant_id" uuid,
  "prompt_name" text not null,
  "prompt_version" integer not null constraint bsb_eval_runs_prompt_version_check check ("prompt_version" >= 1),
  "model" text not null,
  "config" jsonb not null default '{}'::jsonb constraint bsb_eval_runs_config_check check (jsonb_typeof("config") = 'object'),
  "scorers" jsonb not null default '[]'::jsonb constraint bsb_eval_runs_scorers_check check (jsonb_typeof("scorers") = 'array'),
  "scorer_hash" text,
  "split" text not null default 'main' constraint bsb_eval_runs_split_check check ("split" in ('main', 'holdout')),
  "status" text not null default 'running' constraint bsb_eval_runs_status_check check ("status" in ('running', 'completed', 'failed', 'cancelled')),
  "summary" jsonb,
  "created_at" timestamptz not null default now(),
  "finished_at" timestamptz
);
create index "eval_runs_dataset_idx" on "better_supabase"."eval_runs" ("dataset_id", "created_at" desc);
alter table "better_supabase"."eval_runs" enable row level security;
revoke all on "better_supabase"."eval_runs" from public, anon, authenticated;
grant all on "better_supabase"."eval_runs" to service_role;

create table "better_supabase"."eval_results" (
  "run_id" uuid not null references "better_supabase"."eval_runs" ("id") on delete cascade,
  "item_id" uuid not null references "better_supabase"."eval_items" ("id") on delete cascade,
  "output" text,
  "scores" jsonb not null default '{}'::jsonb constraint bsb_eval_results_scores_check check (jsonb_typeof("scores") = 'object'),
  "passed" boolean not null,
  "error" text,
  "latency_ms" integer constraint bsb_eval_results_latency_ms_check check ("latency_ms" >= 0),
  "created_at" timestamptz not null default now(),
  primary key ("run_id", "item_id")
);
create index "eval_results_item_idx" on "better_supabase"."eval_results" ("item_id");
alter table "better_supabase"."eval_results" enable row level security;
revoke all on "better_supabase"."eval_results" from public, anon, authenticated;
grant all on "better_supabase"."eval_results" to service_role;

-- Creates a dataset, or returns the one with that name for the tenant.
create or replace function "better_supabase"."create_eval_dataset"(name text, tenant uuid default null, description text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."eval_datasets"%rowtype;
begin
  insert into "better_supabase"."eval_datasets" ("tenant_id", "name", "description")
  values (create_eval_dataset.tenant, create_eval_dataset.name, create_eval_dataset.description)
  on conflict ((coalesce("tenant_id"::text, '')), "name") do update set
    "description" = coalesce(excluded."description", "better_supabase"."eval_datasets"."description")
  returning * into v_row;
  return jsonb_build_object('id', v_row."id", 'tenant_id', v_row."tenant_id", 'name', v_row."name", 'description', v_row."description", 'created_at', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."create_eval_dataset"(text, uuid, text) from public, anon, authenticated;
grant execute on function "better_supabase"."create_eval_dataset"(text, uuid, text) to service_role;

-- The dataset with that id, or null. The service role's caller compares its
-- tenant with the dataset's before it touches the items. It runs as invoker:
-- only the service role may call it, and the service role reads the table.
create or replace function "better_supabase"."get_eval_dataset"(dataset uuid)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."eval_datasets"%rowtype;
begin
  select x.* into v_row from "better_supabase"."eval_datasets" x where x."id" = get_eval_dataset.dataset;
  if not found then
    return null;
  end if;
  return jsonb_build_object('id', v_row."id", 'tenant_id', v_row."tenant_id", 'name', v_row."name", 'description', v_row."description", 'created_at', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."get_eval_dataset"(uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."get_eval_dataset"(uuid) to service_role;

-- One page of a tenant's datasets (the system's when tenant is null), in name
-- order, each with its item count, run count and the time of its latest run.
-- after is the last name of the previous page. It runs as invoker for the same
-- reason as get_eval_dataset.
create or replace function "better_supabase"."list_eval_datasets"(tenant uuid default null, after text default null, max_rows integer default 50)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_size integer := least(greatest(coalesce(list_eval_datasets.max_rows, 50), 1), 200);
  v_items jsonb;
  v_more boolean;
begin
  select coalesce(jsonb_agg(n.item order by n.name), '[]'::jsonb) into v_items
  from (
    select x."name" as name, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'name', x."name", 'description', x."description", 'created_at', x."created_at") || jsonb_build_object(
      'item_count', (select count(*) from "better_supabase"."eval_items" i where i."dataset_id" = x."id"),
      'run_count', (select count(*) from "better_supabase"."eval_runs" r where r."dataset_id" = x."id"),
      'last_run_at', (select max(r."created_at") from "better_supabase"."eval_runs" r where r."dataset_id" = x."id")
    ) as item
    from "better_supabase"."eval_datasets" x
    where coalesce(x."tenant_id"::text, '') = coalesce(list_eval_datasets.tenant::text, '')
      and (list_eval_datasets.after is null or x."name" > list_eval_datasets.after)
    order by x."name"
    limit v_size + 1
  ) n;
  v_more := jsonb_array_length(v_items) > v_size;
  if v_more then
    v_items := v_items - v_size;
  end if;
  return jsonb_build_object(
    'items', v_items,
    'hasMore', v_more,
    'nextCursor', case when v_more then jsonb_build_array(v_items -> (v_size - 1) ->> 'name') else null end
  );
end;
$$;
revoke execute on function "better_supabase"."list_eval_datasets"(uuid, text, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."list_eval_datasets"(uuid, text, integer) to service_role;

-- A tenant's datasets (the system's when tenant is null) as a keyset page (ADR
-- 1077), by name, each with its item count, run count and latest run. filters
-- is { id (a uuid or a list), search (name), sort (name, createdAt,
-- lastRunAt), direction, facet, count, limit, after, paged, total,
-- totalCap }. It runs as invoker: only the service role calls it.
create or replace function "better_supabase"."page_eval_datasets"(tenant uuid default null, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_eval_datasets.filters, '{}'::jsonb);
  v_search text := case when nullif(trim(v_filters ->> 'search'), '') is null then null
    else '%' || replace(replace(replace(trim(v_filters ->> 'search'), '\', '\\'), '%', '\%'), '_', '\_') || '%' end;
  v_limit integer := least(greatest(coalesce((v_filters ->> 'limit')::integer, 50), 1), 200);
  v_after jsonb := v_filters -> 'after';
  v_paged boolean := coalesce((v_filters ->> 'paged')::boolean, false);
  v_total_cap integer := least(greatest(coalesce((v_filters ->> 'totalCap')::integer, 10000), 1), 100000);
  v_items jsonb;
  v_more boolean;
  v_next jsonb;
  v_total integer;
  v_sort text := nullif(v_filters ->> 'sort', '');
  v_dir text := nullif(v_filters ->> 'direction', '');
  v_facet text := nullif(v_filters ->> 'facet', '');
  v_count boolean := coalesce((v_filters ->> 'count')::boolean, false);
  v_result jsonb;
begin
  if exists (
      select 1
      from jsonb_array_elements_text(
        case
          when jsonb_typeof(v_filters -> 'id') = 'array' then v_filters -> 'id'
          when jsonb_typeof(v_filters -> 'id') in ('string', 'number') then jsonb_build_array(v_filters -> 'id')
          else '[]'::jsonb
        end
      ) s
      where s !~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$'
    ) then
    raise exception 'id is a uuid' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  if v_count then
    select count(*) into v_total from (
      select 1 from "better_supabase"."eval_datasets" x
      where coalesce(x."tenant_id"::text, '') = coalesce(page_eval_datasets.tenant::text, '')
        and (
      not (
        v_filters -> 'id' is not null
        and jsonb_typeof(v_filters -> 'id') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'id') = 'array'
          and jsonb_array_length(v_filters -> 'id') = 0
        )
      )
      or x."id" = any((case
        when jsonb_typeof(v_filters -> 'id') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'id'))
        else array[v_filters ->> 'id']
      end)::uuid[])
    )
        and (v_search is null or x."name" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('name', 'createdAt', 'lastRunAt') then
    raise exception 'sort is one of name, createdAt, lastRunAt' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'name', x."name", 'description', x."description", 'created_at', x."created_at") || jsonb_build_object(
      'item_count', (select count(*) from "better_supabase"."eval_items" i where i."dataset_id" = x."id"),
      'run_count', (select count(*) from "better_supabase"."eval_runs" y where y."dataset_id" = x."id"),
      'last_run_at', (select max(y."created_at") from "better_supabase"."eval_runs" y where y."dataset_id" = x."id")
    ) as j, jsonb_build_array((x."name")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."eval_datasets" x
      where coalesce(x."tenant_id"::text, '') = coalesce(page_eval_datasets.tenant::text, '')
        and (
      not (
        v_filters -> 'id' is not null
        and jsonb_typeof(v_filters -> 'id') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'id') = 'array'
          and jsonb_array_length(v_filters -> 'id') = 0
        )
      )
      or x."id" = any((case
        when jsonb_typeof(v_filters -> 'id') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'id'))
        else array[v_filters ->> 'id']
      end)::uuid[])
    )
        and (v_search is null or x."name" ilike v_search)
        and (v_after is null or (x."name", x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by x."name" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'name', x."name", 'description', x."description", 'created_at', x."created_at") || jsonb_build_object(
      'item_count', (select count(*) from "better_supabase"."eval_items" i where i."dataset_id" = x."id"),
      'run_count', (select count(*) from "better_supabase"."eval_runs" y where y."dataset_id" = x."id"),
      'last_run_at', (select max(y."created_at") from "better_supabase"."eval_runs" y where y."dataset_id" = x."id")
    ) as j, jsonb_build_array((x."name")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."eval_datasets" x
      where coalesce(x."tenant_id"::text, '') = coalesce(page_eval_datasets.tenant::text, '')
        and (
      not (
        v_filters -> 'id' is not null
        and jsonb_typeof(v_filters -> 'id') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'id') = 'array'
          and jsonb_array_length(v_filters -> 'id') = 0
        )
      )
      or x."id" = any((case
        when jsonb_typeof(v_filters -> 'id') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'id'))
        else array[v_filters ->> 'id']
      end)::uuid[])
    )
        and (v_search is null or x."name" ilike v_search)
        and (v_after is null or (
          x."name" <= (v_after ->> 0)::text
          and (
            (x."name" < (v_after ->> 0)::text)
            or (x."name" = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."name" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'name', x."name", 'description', x."description", 'created_at', x."created_at") || jsonb_build_object(
      'item_count', (select count(*) from "better_supabase"."eval_items" i where i."dataset_id" = x."id"),
      'run_count', (select count(*) from "better_supabase"."eval_runs" y where y."dataset_id" = x."id"),
      'last_run_at', (select max(y."created_at") from "better_supabase"."eval_runs" y where y."dataset_id" = x."id")
    ) as j, jsonb_build_array((x."name")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."eval_datasets" x
      where coalesce(x."tenant_id"::text, '') = coalesce(page_eval_datasets.tenant::text, '')
        and (
      not (
        v_filters -> 'id' is not null
        and jsonb_typeof(v_filters -> 'id') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'id') = 'array'
          and jsonb_array_length(v_filters -> 'id') = 0
        )
      )
      or x."id" = any((case
        when jsonb_typeof(v_filters -> 'id') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'id'))
        else array[v_filters ->> 'id']
      end)::uuid[])
    )
        and (v_search is null or x."name" ilike v_search)
        and (v_after is null or (x."name", x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by x."name" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'name', x."name", 'description', x."description", 'created_at', x."created_at") || jsonb_build_object(
      'item_count', (select count(*) from "better_supabase"."eval_items" i where i."dataset_id" = x."id"),
      'run_count', (select count(*) from "better_supabase"."eval_runs" y where y."dataset_id" = x."id"),
      'last_run_at', (select max(y."created_at") from "better_supabase"."eval_runs" y where y."dataset_id" = x."id")
    ) as j, jsonb_build_array((x."name")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."eval_datasets" x
      where coalesce(x."tenant_id"::text, '') = coalesce(page_eval_datasets.tenant::text, '')
        and (
      not (
        v_filters -> 'id' is not null
        and jsonb_typeof(v_filters -> 'id') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'id') = 'array'
          and jsonb_array_length(v_filters -> 'id') = 0
        )
      )
      or x."id" = any((case
        when jsonb_typeof(v_filters -> 'id') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'id'))
        else array[v_filters ->> 'id']
      end)::uuid[])
    )
        and (v_search is null or x."name" ilike v_search)
        and (v_after is null or (
          x."name" <= (v_after ->> 0)::text
          and (
            (x."name" < (v_after ->> 0)::text)
            or (x."name" = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."name" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'name', x."name", 'description', x."description", 'created_at', x."created_at") || jsonb_build_object(
      'item_count', (select count(*) from "better_supabase"."eval_items" i where i."dataset_id" = x."id"),
      'run_count', (select count(*) from "better_supabase"."eval_runs" y where y."dataset_id" = x."id"),
      'last_run_at', (select max(y."created_at") from "better_supabase"."eval_runs" y where y."dataset_id" = x."id")
    ) as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."eval_datasets" x
      where coalesce(x."tenant_id"::text, '') = coalesce(page_eval_datasets.tenant::text, '')
        and (
      not (
        v_filters -> 'id' is not null
        and jsonb_typeof(v_filters -> 'id') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'id') = 'array'
          and jsonb_array_length(v_filters -> 'id') = 0
        )
      )
      or x."id" = any((case
        when jsonb_typeof(v_filters -> 'id') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'id'))
        else array[v_filters ->> 'id']
      end)::uuid[])
    )
        and (v_search is null or x."name" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'name', x."name", 'description', x."description", 'created_at', x."created_at") || jsonb_build_object(
      'item_count', (select count(*) from "better_supabase"."eval_items" i where i."dataset_id" = x."id"),
      'run_count', (select count(*) from "better_supabase"."eval_runs" y where y."dataset_id" = x."id"),
      'last_run_at', (select max(y."created_at") from "better_supabase"."eval_runs" y where y."dataset_id" = x."id")
    ) as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."eval_datasets" x
      where coalesce(x."tenant_id"::text, '') = coalesce(page_eval_datasets.tenant::text, '')
        and (
      not (
        v_filters -> 'id' is not null
        and jsonb_typeof(v_filters -> 'id') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'id') = 'array'
          and jsonb_array_length(v_filters -> 'id') = 0
        )
      )
      or x."id" = any((case
        when jsonb_typeof(v_filters -> 'id') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'id'))
        else array[v_filters ->> 'id']
      end)::uuid[])
    )
        and (v_search is null or x."name" ilike v_search)
        and (v_after is null or (
          x."created_at" <= (v_after ->> 0)::timestamptz
          and (
            (x."created_at" < (v_after ->> 0)::timestamptz)
            or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'lastRunAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'name', x."name", 'description', x."description", 'created_at', x."created_at") || jsonb_build_object(
      'item_count', (select count(*) from "better_supabase"."eval_items" i where i."dataset_id" = x."id"),
      'run_count', (select count(*) from "better_supabase"."eval_runs" y where y."dataset_id" = x."id"),
      'last_run_at', (select max(y."created_at") from "better_supabase"."eval_runs" y where y."dataset_id" = x."id")
    ) as j, jsonb_build_array((coalesce((select max(y."created_at") from "better_supabase"."eval_runs" y where y."dataset_id" = x."id"), 'epoch'::timestamptz))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."eval_datasets" x
      where coalesce(x."tenant_id"::text, '') = coalesce(page_eval_datasets.tenant::text, '')
        and (
      not (
        v_filters -> 'id' is not null
        and jsonb_typeof(v_filters -> 'id') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'id') = 'array'
          and jsonb_array_length(v_filters -> 'id') = 0
        )
      )
      or x."id" = any((case
        when jsonb_typeof(v_filters -> 'id') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'id'))
        else array[v_filters ->> 'id']
      end)::uuid[])
    )
        and (v_search is null or x."name" ilike v_search)
        and (v_after is null or (coalesce((select max(y."created_at") from "better_supabase"."eval_runs" y where y."dataset_id" = x."id"), 'epoch'::timestamptz), x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by coalesce((select max(y."created_at") from "better_supabase"."eval_runs" y where y."dataset_id" = x."id"), 'epoch'::timestamptz) asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'lastRunAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'name', x."name", 'description', x."description", 'created_at', x."created_at") || jsonb_build_object(
      'item_count', (select count(*) from "better_supabase"."eval_items" i where i."dataset_id" = x."id"),
      'run_count', (select count(*) from "better_supabase"."eval_runs" y where y."dataset_id" = x."id"),
      'last_run_at', (select max(y."created_at") from "better_supabase"."eval_runs" y where y."dataset_id" = x."id")
    ) as j, jsonb_build_array((coalesce((select max(y."created_at") from "better_supabase"."eval_runs" y where y."dataset_id" = x."id"), 'epoch'::timestamptz))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."eval_datasets" x
      where coalesce(x."tenant_id"::text, '') = coalesce(page_eval_datasets.tenant::text, '')
        and (
      not (
        v_filters -> 'id' is not null
        and jsonb_typeof(v_filters -> 'id') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'id') = 'array'
          and jsonb_array_length(v_filters -> 'id') = 0
        )
      )
      or x."id" = any((case
        when jsonb_typeof(v_filters -> 'id') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'id'))
        else array[v_filters ->> 'id']
      end)::uuid[])
    )
        and (v_search is null or x."name" ilike v_search)
        and (v_after is null or (
          coalesce((select max(y."created_at") from "better_supabase"."eval_runs" y where y."dataset_id" = x."id"), 'epoch'::timestamptz) <= (v_after ->> 0)::timestamptz
          and (
            (coalesce((select max(y."created_at") from "better_supabase"."eval_runs" y where y."dataset_id" = x."id"), 'epoch'::timestamptz) < (v_after ->> 0)::timestamptz)
            or (coalesce((select max(y."created_at") from "better_supabase"."eval_runs" y where y."dataset_id" = x."id"), 'epoch'::timestamptz) = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by coalesce((select max(y."created_at") from "better_supabase"."eval_runs" y where y."dataset_id" = x."id"), 'epoch'::timestamptz) desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."eval_datasets" x
      where coalesce(x."tenant_id"::text, '') = coalesce(page_eval_datasets.tenant::text, '')
        and (
      not (
        v_filters -> 'id' is not null
        and jsonb_typeof(v_filters -> 'id') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'id') = 'array'
          and jsonb_array_length(v_filters -> 'id') = 0
        )
      )
      or x."id" = any((case
        when jsonb_typeof(v_filters -> 'id') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'id'))
        else array[v_filters ->> 'id']
      end)::uuid[])
    )
        and (v_search is null or x."name" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."page_eval_datasets"(uuid, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."page_eval_datasets"(uuid, jsonb) to service_role;

-- A tenant's runs (the system's when tenant is null) as a keyset page (ADR
-- 1077), newest first. filters is { datasetId (a uuid or a list), status,
-- model, promptName (a value or a list), search (prompt name, model), sort
-- (createdAt, finishedAt), direction, facet, count, limit, after,
-- paged, total, totalCap }.
create or replace function "better_supabase"."page_eval_runs"(tenant uuid default null, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_eval_runs.filters, '{}'::jsonb);
  v_search text := case when nullif(trim(v_filters ->> 'search'), '') is null then null
    else '%' || replace(replace(replace(trim(v_filters ->> 'search'), '\', '\\'), '%', '\%'), '_', '\_') || '%' end;
  v_limit integer := least(greatest(coalesce((v_filters ->> 'limit')::integer, 50), 1), 200);
  v_after jsonb := v_filters -> 'after';
  v_paged boolean := coalesce((v_filters ->> 'paged')::boolean, false);
  v_total_cap integer := least(greatest(coalesce((v_filters ->> 'totalCap')::integer, 10000), 1), 100000);
  v_items jsonb;
  v_more boolean;
  v_next jsonb;
  v_total integer;
  v_sort text := nullif(v_filters ->> 'sort', '');
  v_dir text := nullif(v_filters ->> 'direction', '');
  v_facet text := nullif(v_filters ->> 'facet', '');
  v_count boolean := coalesce((v_filters ->> 'count')::boolean, false);
  v_result jsonb;
begin
  if exists (
      select 1
      from jsonb_array_elements_text(
        case
          when jsonb_typeof(v_filters -> 'datasetId') = 'array' then v_filters -> 'datasetId'
          when jsonb_typeof(v_filters -> 'datasetId') in ('string', 'number') then jsonb_build_array(v_filters -> 'datasetId')
          else '[]'::jsonb
        end
      ) s
      where s !~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$'
    ) then
    raise exception 'datasetId is a uuid' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('status', 'model', 'promptName') then
      raise exception 'facet is one of status, model, promptName' using errcode = '22023', hint = 'AI_EVAL_INVALID';
    end if;
    with s as (
      select (case v_facet when 'status' then (x."status")::text when 'model' then (x."model")::text when 'promptName' then (x."prompt_name")::text end) as v
      from "better_supabase"."eval_runs" x
      where coalesce(x."tenant_id"::text, '') = coalesce(page_eval_runs.tenant::text, '')
        and (
      not (
        v_filters -> 'datasetId' is not null
        and jsonb_typeof(v_filters -> 'datasetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'datasetId') = 'array'
          and jsonb_array_length(v_filters -> 'datasetId') = 0
        )
      )
      or x."dataset_id" = any((case
        when jsonb_typeof(v_filters -> 'datasetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'datasetId'))
        else array[v_filters ->> 'datasetId']
      end)::uuid[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'model' is not null
        and jsonb_typeof(v_filters -> 'model') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'model') = 'array'
          and jsonb_array_length(v_filters -> 'model') = 0
        )
      )
      or (x."model")::text = any((case
        when jsonb_typeof(v_filters -> 'model') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'model'))
        else array[v_filters ->> 'model']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'promptName' is not null
        and jsonb_typeof(v_filters -> 'promptName') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'promptName') = 'array'
          and jsonb_array_length(v_filters -> 'promptName') = 0
        )
      )
      or (x."prompt_name")::text = any((case
        when jsonb_typeof(v_filters -> 'promptName') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'promptName'))
        else array[v_filters ->> 'promptName']
      end)::text[])
    )
        and (v_search is null or x."prompt_name" ilike v_search or x."model" ilike v_search)
      limit v_total_cap + 1
    )
    select jsonb_build_object('facet', v_facet, 'values', coalesce(jsonb_agg(jsonb_build_object('value', g.v, 'count', jsonb_build_object('value', g.n, 'exact', g.exact)) order by g.n desc, g.v), '[]'::jsonb))
    into v_result
    from (
      select s.v, count(*) as n, (select count(*) from s) <= v_total_cap as exact
      from s where s.v is not null group by s.v order by n desc, s.v limit 100
    ) g;
    return v_result;
  end if;
  if v_count then
    select count(*) into v_total from (
      select 1 from "better_supabase"."eval_runs" x
      where coalesce(x."tenant_id"::text, '') = coalesce(page_eval_runs.tenant::text, '')
        and (
      not (
        v_filters -> 'datasetId' is not null
        and jsonb_typeof(v_filters -> 'datasetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'datasetId') = 'array'
          and jsonb_array_length(v_filters -> 'datasetId') = 0
        )
      )
      or x."dataset_id" = any((case
        when jsonb_typeof(v_filters -> 'datasetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'datasetId'))
        else array[v_filters ->> 'datasetId']
      end)::uuid[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'model' is not null
        and jsonb_typeof(v_filters -> 'model') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'model') = 'array'
          and jsonb_array_length(v_filters -> 'model') = 0
        )
      )
      or (x."model")::text = any((case
        when jsonb_typeof(v_filters -> 'model') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'model'))
        else array[v_filters ->> 'model']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'promptName' is not null
        and jsonb_typeof(v_filters -> 'promptName') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'promptName') = 'array'
          and jsonb_array_length(v_filters -> 'promptName') = 0
        )
      )
      or (x."prompt_name")::text = any((case
        when jsonb_typeof(v_filters -> 'promptName') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'promptName'))
        else array[v_filters ->> 'promptName']
      end)::text[])
    )
        and (v_search is null or x."prompt_name" ilike v_search or x."model" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('createdAt', 'finishedAt') then
    raise exception 'sort is one of createdAt, finishedAt' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'dataset_id', x."dataset_id", 'tenant_id', x."tenant_id", 'prompt_name', x."prompt_name", 'prompt_version', x."prompt_version", 'model', x."model", 'config', x."config", 'scorers', x."scorers", 'scorer_hash', x."scorer_hash", 'split', x."split", 'status', x."status", 'summary', x."summary", 'created_at', x."created_at", 'finished_at', x."finished_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."eval_runs" x
      where coalesce(x."tenant_id"::text, '') = coalesce(page_eval_runs.tenant::text, '')
        and (
      not (
        v_filters -> 'datasetId' is not null
        and jsonb_typeof(v_filters -> 'datasetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'datasetId') = 'array'
          and jsonb_array_length(v_filters -> 'datasetId') = 0
        )
      )
      or x."dataset_id" = any((case
        when jsonb_typeof(v_filters -> 'datasetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'datasetId'))
        else array[v_filters ->> 'datasetId']
      end)::uuid[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'model' is not null
        and jsonb_typeof(v_filters -> 'model') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'model') = 'array'
          and jsonb_array_length(v_filters -> 'model') = 0
        )
      )
      or (x."model")::text = any((case
        when jsonb_typeof(v_filters -> 'model') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'model'))
        else array[v_filters ->> 'model']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'promptName' is not null
        and jsonb_typeof(v_filters -> 'promptName') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'promptName') = 'array'
          and jsonb_array_length(v_filters -> 'promptName') = 0
        )
      )
      or (x."prompt_name")::text = any((case
        when jsonb_typeof(v_filters -> 'promptName') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'promptName'))
        else array[v_filters ->> 'promptName']
      end)::text[])
    )
        and (v_search is null or x."prompt_name" ilike v_search or x."model" ilike v_search)
        and (v_after is null or (
          x."created_at" >= (v_after ->> 0)::timestamptz
          and (
            (x."created_at" > (v_after ->> 0)::timestamptz)
            or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by x."created_at" asc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'dataset_id', x."dataset_id", 'tenant_id', x."tenant_id", 'prompt_name', x."prompt_name", 'prompt_version', x."prompt_version", 'model', x."model", 'config', x."config", 'scorers', x."scorers", 'scorer_hash', x."scorer_hash", 'split', x."split", 'status', x."status", 'summary', x."summary", 'created_at', x."created_at", 'finished_at', x."finished_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."eval_runs" x
      where coalesce(x."tenant_id"::text, '') = coalesce(page_eval_runs.tenant::text, '')
        and (
      not (
        v_filters -> 'datasetId' is not null
        and jsonb_typeof(v_filters -> 'datasetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'datasetId') = 'array'
          and jsonb_array_length(v_filters -> 'datasetId') = 0
        )
      )
      or x."dataset_id" = any((case
        when jsonb_typeof(v_filters -> 'datasetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'datasetId'))
        else array[v_filters ->> 'datasetId']
      end)::uuid[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'model' is not null
        and jsonb_typeof(v_filters -> 'model') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'model') = 'array'
          and jsonb_array_length(v_filters -> 'model') = 0
        )
      )
      or (x."model")::text = any((case
        when jsonb_typeof(v_filters -> 'model') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'model'))
        else array[v_filters ->> 'model']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'promptName' is not null
        and jsonb_typeof(v_filters -> 'promptName') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'promptName') = 'array'
          and jsonb_array_length(v_filters -> 'promptName') = 0
        )
      )
      or (x."prompt_name")::text = any((case
        when jsonb_typeof(v_filters -> 'promptName') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'promptName'))
        else array[v_filters ->> 'promptName']
      end)::text[])
    )
        and (v_search is null or x."prompt_name" ilike v_search or x."model" ilike v_search)
        and (v_after is null or (x."created_at", x."id") < ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" desc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'dataset_id', x."dataset_id", 'tenant_id', x."tenant_id", 'prompt_name', x."prompt_name", 'prompt_version', x."prompt_version", 'model', x."model", 'config', x."config", 'scorers', x."scorers", 'scorer_hash', x."scorer_hash", 'split', x."split", 'status', x."status", 'summary', x."summary", 'created_at', x."created_at", 'finished_at', x."finished_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."eval_runs" x
      where coalesce(x."tenant_id"::text, '') = coalesce(page_eval_runs.tenant::text, '')
        and (
      not (
        v_filters -> 'datasetId' is not null
        and jsonb_typeof(v_filters -> 'datasetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'datasetId') = 'array'
          and jsonb_array_length(v_filters -> 'datasetId') = 0
        )
      )
      or x."dataset_id" = any((case
        when jsonb_typeof(v_filters -> 'datasetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'datasetId'))
        else array[v_filters ->> 'datasetId']
      end)::uuid[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'model' is not null
        and jsonb_typeof(v_filters -> 'model') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'model') = 'array'
          and jsonb_array_length(v_filters -> 'model') = 0
        )
      )
      or (x."model")::text = any((case
        when jsonb_typeof(v_filters -> 'model') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'model'))
        else array[v_filters ->> 'model']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'promptName' is not null
        and jsonb_typeof(v_filters -> 'promptName') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'promptName') = 'array'
          and jsonb_array_length(v_filters -> 'promptName') = 0
        )
      )
      or (x."prompt_name")::text = any((case
        when jsonb_typeof(v_filters -> 'promptName') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'promptName'))
        else array[v_filters ->> 'promptName']
      end)::text[])
    )
        and (v_search is null or x."prompt_name" ilike v_search or x."model" ilike v_search)
        and (v_after is null or (
          x."created_at" >= (v_after ->> 0)::timestamptz
          and (
            (x."created_at" > (v_after ->> 0)::timestamptz)
            or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by x."created_at" asc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'dataset_id', x."dataset_id", 'tenant_id', x."tenant_id", 'prompt_name', x."prompt_name", 'prompt_version', x."prompt_version", 'model', x."model", 'config', x."config", 'scorers', x."scorers", 'scorer_hash', x."scorer_hash", 'split', x."split", 'status', x."status", 'summary', x."summary", 'created_at', x."created_at", 'finished_at', x."finished_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."eval_runs" x
      where coalesce(x."tenant_id"::text, '') = coalesce(page_eval_runs.tenant::text, '')
        and (
      not (
        v_filters -> 'datasetId' is not null
        and jsonb_typeof(v_filters -> 'datasetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'datasetId') = 'array'
          and jsonb_array_length(v_filters -> 'datasetId') = 0
        )
      )
      or x."dataset_id" = any((case
        when jsonb_typeof(v_filters -> 'datasetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'datasetId'))
        else array[v_filters ->> 'datasetId']
      end)::uuid[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'model' is not null
        and jsonb_typeof(v_filters -> 'model') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'model') = 'array'
          and jsonb_array_length(v_filters -> 'model') = 0
        )
      )
      or (x."model")::text = any((case
        when jsonb_typeof(v_filters -> 'model') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'model'))
        else array[v_filters ->> 'model']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'promptName' is not null
        and jsonb_typeof(v_filters -> 'promptName') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'promptName') = 'array'
          and jsonb_array_length(v_filters -> 'promptName') = 0
        )
      )
      or (x."prompt_name")::text = any((case
        when jsonb_typeof(v_filters -> 'promptName') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'promptName'))
        else array[v_filters ->> 'promptName']
      end)::text[])
    )
        and (v_search is null or x."prompt_name" ilike v_search or x."model" ilike v_search)
        and (v_after is null or (x."created_at", x."id") < ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" desc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'finishedAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'dataset_id', x."dataset_id", 'tenant_id', x."tenant_id", 'prompt_name', x."prompt_name", 'prompt_version', x."prompt_version", 'model', x."model", 'config', x."config", 'scorers', x."scorers", 'scorer_hash', x."scorer_hash", 'split', x."split", 'status', x."status", 'summary', x."summary", 'created_at', x."created_at", 'finished_at', x."finished_at") as j, jsonb_build_array((coalesce(x."finished_at", 'epoch'::timestamptz))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."eval_runs" x
      where coalesce(x."tenant_id"::text, '') = coalesce(page_eval_runs.tenant::text, '')
        and (
      not (
        v_filters -> 'datasetId' is not null
        and jsonb_typeof(v_filters -> 'datasetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'datasetId') = 'array'
          and jsonb_array_length(v_filters -> 'datasetId') = 0
        )
      )
      or x."dataset_id" = any((case
        when jsonb_typeof(v_filters -> 'datasetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'datasetId'))
        else array[v_filters ->> 'datasetId']
      end)::uuid[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'model' is not null
        and jsonb_typeof(v_filters -> 'model') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'model') = 'array'
          and jsonb_array_length(v_filters -> 'model') = 0
        )
      )
      or (x."model")::text = any((case
        when jsonb_typeof(v_filters -> 'model') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'model'))
        else array[v_filters ->> 'model']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'promptName' is not null
        and jsonb_typeof(v_filters -> 'promptName') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'promptName') = 'array'
          and jsonb_array_length(v_filters -> 'promptName') = 0
        )
      )
      or (x."prompt_name")::text = any((case
        when jsonb_typeof(v_filters -> 'promptName') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'promptName'))
        else array[v_filters ->> 'promptName']
      end)::text[])
    )
        and (v_search is null or x."prompt_name" ilike v_search or x."model" ilike v_search)
        and (v_after is null or (
          coalesce(x."finished_at", 'epoch'::timestamptz) >= (v_after ->> 0)::timestamptz
          and (
            (coalesce(x."finished_at", 'epoch'::timestamptz) > (v_after ->> 0)::timestamptz)
            or (coalesce(x."finished_at", 'epoch'::timestamptz) = (v_after ->> 0)::timestamptz and x."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by coalesce(x."finished_at", 'epoch'::timestamptz) asc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'finishedAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'dataset_id', x."dataset_id", 'tenant_id', x."tenant_id", 'prompt_name', x."prompt_name", 'prompt_version', x."prompt_version", 'model', x."model", 'config', x."config", 'scorers', x."scorers", 'scorer_hash', x."scorer_hash", 'split', x."split", 'status', x."status", 'summary', x."summary", 'created_at', x."created_at", 'finished_at', x."finished_at") as j, jsonb_build_array((coalesce(x."finished_at", 'epoch'::timestamptz))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."eval_runs" x
      where coalesce(x."tenant_id"::text, '') = coalesce(page_eval_runs.tenant::text, '')
        and (
      not (
        v_filters -> 'datasetId' is not null
        and jsonb_typeof(v_filters -> 'datasetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'datasetId') = 'array'
          and jsonb_array_length(v_filters -> 'datasetId') = 0
        )
      )
      or x."dataset_id" = any((case
        when jsonb_typeof(v_filters -> 'datasetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'datasetId'))
        else array[v_filters ->> 'datasetId']
      end)::uuid[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'model' is not null
        and jsonb_typeof(v_filters -> 'model') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'model') = 'array'
          and jsonb_array_length(v_filters -> 'model') = 0
        )
      )
      or (x."model")::text = any((case
        when jsonb_typeof(v_filters -> 'model') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'model'))
        else array[v_filters ->> 'model']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'promptName' is not null
        and jsonb_typeof(v_filters -> 'promptName') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'promptName') = 'array'
          and jsonb_array_length(v_filters -> 'promptName') = 0
        )
      )
      or (x."prompt_name")::text = any((case
        when jsonb_typeof(v_filters -> 'promptName') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'promptName'))
        else array[v_filters ->> 'promptName']
      end)::text[])
    )
        and (v_search is null or x."prompt_name" ilike v_search or x."model" ilike v_search)
        and (v_after is null or (coalesce(x."finished_at", 'epoch'::timestamptz), x."id") < ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by coalesce(x."finished_at", 'epoch'::timestamptz) desc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."eval_runs" x
      where coalesce(x."tenant_id"::text, '') = coalesce(page_eval_runs.tenant::text, '')
        and (
      not (
        v_filters -> 'datasetId' is not null
        and jsonb_typeof(v_filters -> 'datasetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'datasetId') = 'array'
          and jsonb_array_length(v_filters -> 'datasetId') = 0
        )
      )
      or x."dataset_id" = any((case
        when jsonb_typeof(v_filters -> 'datasetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'datasetId'))
        else array[v_filters ->> 'datasetId']
      end)::uuid[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'model' is not null
        and jsonb_typeof(v_filters -> 'model') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'model') = 'array'
          and jsonb_array_length(v_filters -> 'model') = 0
        )
      )
      or (x."model")::text = any((case
        when jsonb_typeof(v_filters -> 'model') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'model'))
        else array[v_filters ->> 'model']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'promptName' is not null
        and jsonb_typeof(v_filters -> 'promptName') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'promptName') = 'array'
          and jsonb_array_length(v_filters -> 'promptName') = 0
        )
      )
      or (x."prompt_name")::text = any((case
        when jsonb_typeof(v_filters -> 'promptName') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'promptName'))
        else array[v_filters ->> 'promptName']
      end)::text[])
    )
        and (v_search is null or x."prompt_name" ilike v_search or x."model" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."page_eval_runs"(uuid, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."page_eval_runs"(uuid, jsonb) to service_role;

-- Adds items, each an object with input and optionally expected, metadata and
-- split (main or holdout). Returns the number added; a dataset holds at most 5000.
create or replace function "better_supabase"."create_eval_items"(dataset uuid, items jsonb)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_count integer;
begin
  if not exists (select 1 from "better_supabase"."eval_datasets" x where x."id" = create_eval_items.dataset) then
    raise exception 'No eval dataset %', create_eval_items.dataset using errcode = 'P0002', hint = 'AI_EVAL_DATASET_NOT_FOUND';
  end if;
  if jsonb_typeof(create_eval_items.items) is distinct from 'array' then
    raise exception 'items must be a JSON array' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  if exists (select 1 from jsonb_array_elements(create_eval_items.items) e where jsonb_typeof(e.value) <> 'object' or not (e.value ? 'input')) then
    raise exception 'every item needs an input' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  if exists (select 1 from jsonb_array_elements(create_eval_items.items) e where coalesce(e.value ->> 'split', 'main') not in ('main', 'holdout')) then
    raise exception 'split must be main or holdout' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  if (select count(*) from "better_supabase"."eval_items" x where x."dataset_id" = create_eval_items.dataset) + jsonb_array_length(create_eval_items.items) > 5000 then
    raise exception 'A dataset holds at most 5000 items' using errcode = '54000', hint = 'AI_EVAL_DATASET_FULL';
  end if;
  insert into "better_supabase"."eval_items" ("dataset_id", "input", "expected", "metadata", "split")
  select create_eval_items.dataset, e.value -> 'input', e.value -> 'expected', coalesce(e.value -> 'metadata', '{}'::jsonb), coalesce(e.value ->> 'split', 'main')
  from jsonb_array_elements(create_eval_items.items) e;
  get diagnostics v_count = row_count;
  return v_count;
end;
$$;
revoke execute on function "better_supabase"."create_eval_items"(uuid, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."create_eval_items"(uuid, jsonb) to service_role;

-- Needs the ai-chat block, which is not installed here.
create or replace function "better_supabase"."create_eval_items_from_feedback"(dataset uuid, rating integer default -1, since timestamptz default null, max_rows integer default 100)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
begin
  raise exception 'create_eval_items_from_feedback needs the ai-chat block' using errcode = '55000', hint = 'AI_EVAL_FEEDBACK_UNAVAILABLE';
end;
$$;
revoke execute on function "better_supabase"."create_eval_items_from_feedback"(uuid, integer, timestamptz, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."create_eval_items_from_feedback"(uuid, integer, timestamptz, integer) to service_role;

-- The items of a dataset in id order after the given id. With pending_run,
-- only the items of that run's split that it has no result for yet, so a job
-- can resume.
create or replace function "better_supabase"."list_eval_items"(dataset uuid, pending_run uuid default null, after uuid default null, max_rows integer default 100)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', p."id", 'dataset_id', p."dataset_id", 'input', p."input", 'expected', p."expected", 'metadata', p."metadata", 'source_chat_id', p."source_chat_id", 'source_message_id', p."source_message_id", 'split', p."split", 'created_at', p."created_at") order by p."id"), '[]'::jsonb)
    from (
      select x.* from "better_supabase"."eval_items" x
      where x."dataset_id" = list_eval_items.dataset
        and (list_eval_items.after is null or x."id" > list_eval_items.after)
        and (list_eval_items.pending_run is null or (
          x."split" = (select y."split" from "better_supabase"."eval_runs" y where y."id" = list_eval_items.pending_run)
          and not exists (
            select 1 from "better_supabase"."eval_results" y where y."run_id" = list_eval_items.pending_run and y."item_id" = x."id"
          )
        ))
      order by x."id"
      limit least(greatest(coalesce(list_eval_items.max_rows, 100), 1), 1000)
    ) p
  );
end;
$$;
revoke execute on function "better_supabase"."list_eval_items"(uuid, uuid, uuid, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."list_eval_items"(uuid, uuid, uuid, integer) to service_role;

-- Starts a run of a dataset against one prompt version and model. config
-- holds what else decides the output (provider, temperature, topP,
-- maxOutputTokens, seed), so a compare can tell runs apart. scorers describes
-- the scorers the run uses and is kept with it, with a hash compare checks. An
-- llm_judge scorer needs a judgeModel other than the model under test, since a
-- model never grades itself. split is the part of the dataset the run covers.
-- calibration refuses an llm_judge scorer whose latest calibration is below its
-- minAgreementBps or has fewer labels than its minItems (20 without one).

create or replace function "better_supabase"."create_eval_run"(dataset uuid, prompt_name text, prompt_version integer, model text, scorers jsonb default '[]'::jsonb, config jsonb default '{}'::jsonb, split text default 'main', calibration jsonb default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_dataset "better_supabase"."eval_datasets"%rowtype;
  v_row "better_supabase"."eval_runs"%rowtype;
  v_scorers jsonb := coalesce(create_eval_run.scorers, '[]'::jsonb);
  v_config jsonb := coalesce(create_eval_run.config, '{}'::jsonb);
begin
  select x.* into v_dataset from "better_supabase"."eval_datasets" x where x."id" = create_eval_run.dataset;
  if not found then
    raise exception 'No eval dataset %', create_eval_run.dataset using errcode = 'P0002', hint = 'AI_EVAL_DATASET_NOT_FOUND';
  end if;
  if jsonb_typeof(v_scorers) <> 'array' or jsonb_typeof(v_config) <> 'object' then
    raise exception 'scorers must be a JSON array and config a JSON object' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  if exists (
    select 1 from jsonb_array_elements(v_scorers) e
    where e.value ->> 'kind' = 'llm_judge' and coalesce(e.value ->> 'judgeModel', '') = ''
  ) then
    raise exception 'An llm_judge scorer needs a judgeModel' using errcode = '22023', hint = 'AI_EVAL_JUDGE_INVALID';
  end if;
  if exists (
    select 1 from jsonb_array_elements(v_scorers) e
    where e.value ->> 'kind' = 'llm_judge' and e.value ->> 'judgeModel' = create_eval_run.model
  ) then
    raise exception 'The judge model % is the model under test', create_eval_run.model using errcode = '22023', hint = 'AI_EVAL_JUDGE_INVALID';
  end if;
  if coalesce(create_eval_run.split, 'main') not in ('main', 'holdout') then
    raise exception 'split must be main or holdout' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  if create_eval_run.calibration is not null then
    if jsonb_typeof(create_eval_run.calibration) <> 'object' or jsonb_typeof(create_eval_run.calibration -> 'minAgreementBps') is distinct from 'number' then
      raise exception 'calibration needs a minAgreementBps' using errcode = '22023', hint = 'AI_EVAL_INVALID';
    end if;
    if exists (
      select 1 from jsonb_array_elements(v_scorers) e
      where e.value ->> 'kind' = 'llm_judge' and not exists (
        select 1 from (
          select k."agreement_bps" as agreement, k."items" as labelled
          from "better_supabase"."eval_calibrations" k
          where k."scorer_hash" = encode(extensions.digest(e.value::text, 'sha256'), 'hex')
            and (k."tenant_id" is null or k."tenant_id" = v_dataset."tenant_id")
          order by k."created_at" desc limit 1
        ) latest
        where latest.agreement >= (create_eval_run.calibration ->> 'minAgreementBps')::numeric
          and latest.labelled >= coalesce((create_eval_run.calibration ->> 'minItems')::numeric, 20)
      )
    ) then
      raise exception 'An llm_judge scorer has no calibration that meets the requirement' using errcode = '22023', hint = 'AI_EVAL_JUDGE_UNCALIBRATED';
    end if;
  end if;
  insert into "better_supabase"."eval_runs" ("dataset_id", "tenant_id", "prompt_name", "prompt_version", "model", "config", "scorers", "scorer_hash", "split")
  values (create_eval_run.dataset, v_dataset."tenant_id", create_eval_run.prompt_name, create_eval_run.prompt_version, create_eval_run.model, v_config, v_scorers, encode(extensions.digest(v_scorers::text, 'sha256'), 'hex'), coalesce(create_eval_run.split, 'main'))
  returning * into v_row;
  return jsonb_build_object('id', v_row."id", 'dataset_id', v_row."dataset_id", 'tenant_id', v_row."tenant_id", 'prompt_name', v_row."prompt_name", 'prompt_version', v_row."prompt_version", 'model', v_row."model", 'config', v_row."config", 'scorers', v_row."scorers", 'scorer_hash', v_row."scorer_hash", 'split', v_row."split", 'status', v_row."status", 'summary', v_row."summary", 'created_at', v_row."created_at", 'finished_at', v_row."finished_at");
end;
$$;
revoke execute on function "better_supabase"."create_eval_run"(uuid, text, integer, text, jsonb, jsonb, text, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."create_eval_run"(uuid, text, integer, text, jsonb, jsonb, text, jsonb) to service_role;

-- Stores the output and scores of one item in a running run, replacing an
-- earlier result so a retried job is safe. scores maps a scorer name to
-- { score, passed, reason }; the result passes when there is no error and
-- every scorer passed.
create or replace function "better_supabase"."record_eval_result"(run uuid, item uuid, output text default null, scores jsonb default '{}'::jsonb, error text default null, latency_ms integer default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_run "better_supabase"."eval_runs"%rowtype;
  v_row "better_supabase"."eval_results"%rowtype;
  v_scores jsonb := coalesce(record_eval_result.scores, '{}'::jsonb);
begin
  select x.* into v_run from "better_supabase"."eval_runs" x where x."id" = record_eval_result.run;
  if not found then
    raise exception 'No eval run %', record_eval_result.run using errcode = 'P0002', hint = 'AI_EVAL_RUN_NOT_FOUND';
  end if;
  if v_run."status" <> 'running' then
    raise exception 'Eval run % is closed', record_eval_result.run using errcode = '55000', hint = 'AI_EVAL_RUN_CLOSED';
  end if;
  if not exists (select 1 from "better_supabase"."eval_items" x where x."id" = record_eval_result.item and x."dataset_id" = v_run."dataset_id") then
    raise exception 'No eval item %', record_eval_result.item using errcode = 'P0002', hint = 'AI_EVAL_ITEM_NOT_FOUND';
  end if;
  if jsonb_typeof(v_scores) <> 'object' then
    raise exception 'scores must be a JSON object' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  insert into "better_supabase"."eval_results" ("run_id", "item_id", "output", "scores", "passed", "error", "latency_ms")
  values (record_eval_result.run, record_eval_result.item, record_eval_result.output, v_scores,
    record_eval_result.error is null and not exists (select 1 from jsonb_each(v_scores) e where (e.value ->> 'passed') is distinct from 'true'),
    record_eval_result.error, record_eval_result.latency_ms)
  on conflict ("run_id", "item_id") do update set
    "output" = excluded."output", "scores" = excluded."scores", "passed" = excluded."passed",
    "error" = excluded."error", "latency_ms" = excluded."latency_ms", "created_at" = now()
  returning * into v_row;
  return jsonb_build_object('run_id', v_row."run_id", 'item_id', v_row."item_id", 'output', v_row."output", 'scores', v_row."scores", 'passed', v_row."passed", 'error', v_row."error", 'latency_ms', v_row."latency_ms", 'created_at', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."record_eval_result"(uuid, uuid, text, jsonb, text, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."record_eval_result"(uuid, uuid, text, jsonb, text, integer) to service_role;

-- The totals of a run: results, passed, failed, errored, the pass rate and the
-- average score and pass rate per scorer.
create or replace function "better_supabase"."eval_run_summary"(run uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'total', count(*),
    'passed', count(*) filter (where x."passed"),
    'failed', count(*) filter (where not x."passed" and x."error" is null),
    'errored', count(*) filter (where x."error" is not null),
    'passRate', coalesce(round(avg(case when x."passed" then 1 else 0 end), 4), 0),
    'scorers', coalesce((
      select jsonb_object_agg(t.name, jsonb_build_object('avg', t.mean, 'passRate', t.rate))
      from (
        select e.key as name, round(avg((e.value ->> 'score')::numeric), 4) as mean,
          round(avg(case when (e.value ->> 'passed') = 'true' then 1 else 0 end), 4) as rate
        from "better_supabase"."eval_results" y, jsonb_each(y."scores") e
        where y."run_id" = eval_run_summary.run
        group by e.key
      ) t
    ), '{}'::jsonb)
  )
  from "better_supabase"."eval_results" x where x."run_id" = eval_run_summary.run;
$$;
revoke execute on function "better_supabase"."eval_run_summary"(uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."eval_run_summary"(uuid) to service_role;

-- Closes a running run (completed, failed or cancelled) and stores its summary.
create or replace function "better_supabase"."finish_eval_run"(run uuid, status text default 'completed')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."eval_runs"%rowtype;
begin
  if finish_eval_run.status not in ('completed', 'failed', 'cancelled') then
    raise exception 'status must be completed, failed or cancelled' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  update "better_supabase"."eval_runs" x set "status" = finish_eval_run.status, "summary" = "better_supabase"."eval_run_summary"(finish_eval_run.run), "finished_at" = now()
  where x."id" = finish_eval_run.run and x."status" = 'running'
  returning * into v_row;
  if not found then
    select x.* into v_row from "better_supabase"."eval_runs" x where x."id" = finish_eval_run.run;
    if not found then
      raise exception 'No eval run %', finish_eval_run.run using errcode = 'P0002', hint = 'AI_EVAL_RUN_NOT_FOUND';
    end if;
  end if;
  return jsonb_build_object('id', v_row."id", 'dataset_id', v_row."dataset_id", 'tenant_id', v_row."tenant_id", 'prompt_name', v_row."prompt_name", 'prompt_version', v_row."prompt_version", 'model', v_row."model", 'config', v_row."config", 'scorers', v_row."scorers", 'scorer_hash', v_row."scorer_hash", 'split', v_row."split", 'status', v_row."status", 'summary', v_row."summary", 'created_at', v_row."created_at", 'finished_at', v_row."finished_at");
end;
$$;
revoke execute on function "better_supabase"."finish_eval_run"(uuid, text) from public, anon, authenticated;
grant execute on function "better_supabase"."finish_eval_run"(uuid, text) to service_role;

create or replace function "better_supabase"."get_eval_run"(run uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."eval_runs"%rowtype;
begin
  select x.* into v_row from "better_supabase"."eval_runs" x where x."id" = get_eval_run.run;
  if not found then
    return null;
  end if;
  return jsonb_build_object('id', v_row."id", 'dataset_id', v_row."dataset_id", 'tenant_id', v_row."tenant_id", 'prompt_name', v_row."prompt_name", 'prompt_version', v_row."prompt_version", 'model', v_row."model", 'config', v_row."config", 'scorers', v_row."scorers", 'scorer_hash', v_row."scorer_hash", 'split', v_row."split", 'status', v_row."status", 'summary', v_row."summary", 'created_at', v_row."created_at", 'finished_at', v_row."finished_at");
end;
$$;
revoke execute on function "better_supabase"."get_eval_run"(uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."get_eval_run"(uuid) to service_role;

-- The runs of a dataset, newest first.
create or replace function "better_supabase"."list_eval_runs"(dataset uuid, max_rows integer default 50)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', p."id", 'dataset_id', p."dataset_id", 'tenant_id', p."tenant_id", 'prompt_name', p."prompt_name", 'prompt_version', p."prompt_version", 'model', p."model", 'config', p."config", 'scorers', p."scorers", 'scorer_hash', p."scorer_hash", 'split', p."split", 'status', p."status", 'summary', p."summary", 'created_at', p."created_at", 'finished_at', p."finished_at") order by p."created_at" desc), '[]'::jsonb)
    from (
      select x.* from "better_supabase"."eval_runs" x where x."dataset_id" = list_eval_runs.dataset
      order by x."created_at" desc limit least(greatest(coalesce(list_eval_runs.max_rows, 100), 1), 1000)
    ) p
  );
end;
$$;
revoke execute on function "better_supabase"."list_eval_runs"(uuid, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."list_eval_runs"(uuid, integer) to service_role;

-- The results of a run in item order after the given item, optionally only
-- the ones that did not pass.
create or replace function "better_supabase"."list_eval_results"(run uuid, only_failed boolean default false, after uuid default null, max_rows integer default 100)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  return (
    select coalesce(jsonb_agg(jsonb_build_object('run_id', p."run_id", 'item_id', p."item_id", 'output', p."output", 'scores', p."scores", 'passed', p."passed", 'error', p."error", 'latency_ms', p."latency_ms", 'created_at', p."created_at") order by p."item_id"), '[]'::jsonb)
    from (
      select x.* from "better_supabase"."eval_results" x
      where x."run_id" = list_eval_results.run
        and (not coalesce(list_eval_results.only_failed, false) or not x."passed")
        and (list_eval_results.after is null or x."item_id" > list_eval_results.after)
      order by x."item_id" limit least(greatest(coalesce(list_eval_results.max_rows, 100), 1), 1000)
    ) p
  );
end;
$$;
revoke execute on function "better_supabase"."list_eval_results"(uuid, boolean, uuid, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."list_eval_results"(uuid, boolean, uuid, integer) to service_role;

-- Compares two runs of the same dataset. An item regressed when the base run
-- passed it and the candidate did not, or, with score_drop, when its average
-- score fell by more than that. It improved on the reverse. Items only one run
-- has a result for count as missing. Runs compare only under the same sampling
-- (temperature, topP, maxOutputTokens, seed), split and scorers: a
-- difference is refused unless allow_mismatch is true, and mismatches names
-- each one either way. The model and provider may differ, since that is what
-- a compare usually tests.

create or replace function "better_supabase"."compare_eval_runs"(base uuid, candidate uuid, score_drop numeric default null, allow_mismatch boolean default false)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_base "better_supabase"."eval_runs"%rowtype;
  v_candidate "better_supabase"."eval_runs"%rowtype;
  v_base_summary jsonb;
  v_candidate_summary jsonb;
  v_mismatches jsonb;
begin
  select x.* into v_base from "better_supabase"."eval_runs" x where x."id" = compare_eval_runs.base;
  if not found then
    raise exception 'No eval run %', compare_eval_runs.base using errcode = 'P0002', hint = 'AI_EVAL_RUN_NOT_FOUND';
  end if;
  select x.* into v_candidate from "better_supabase"."eval_runs" x where x."id" = compare_eval_runs.candidate;
  if not found then
    raise exception 'No eval run %', compare_eval_runs.candidate using errcode = 'P0002', hint = 'AI_EVAL_RUN_NOT_FOUND';
  end if;
  if v_base."dataset_id" <> v_candidate."dataset_id" then
    raise exception 'Runs belong to different datasets' using errcode = '22023', hint = 'AI_EVAL_RUN_MISMATCH';
  end if;
  select coalesce(jsonb_agg(k.key order by k.key), '[]'::jsonb) into v_mismatches
  from (
    select c.key from unnest(array['temperature', 'topP', 'maxOutputTokens', 'seed']) as c(key)
    where v_base."config" -> c.key is distinct from v_candidate."config" -> c.key
    union all
    select 'split' where v_base."split" <> v_candidate."split"
    union all
    select 'scorers'
    where coalesce(v_base."scorer_hash", encode(extensions.digest(v_base."scorers"::text, 'sha256'), 'hex'))
      is distinct from coalesce(v_candidate."scorer_hash", encode(extensions.digest(v_candidate."scorers"::text, 'sha256'), 'hex'))
  ) k;
  if jsonb_array_length(v_mismatches) > 0 and not coalesce(compare_eval_runs.allow_mismatch, false) then
    raise exception 'The runs differ in %; pass allow_mismatch to compare them anyway', v_mismatches::text using errcode = '22023', hint = 'AI_EVAL_RUN_MISMATCH';
  end if;
  v_base_summary := "better_supabase"."eval_run_summary"(compare_eval_runs.base);
  v_candidate_summary := "better_supabase"."eval_run_summary"(compare_eval_runs.candidate);
  return (
    with joined as materialized (
      select coalesce(b."item_id", c."item_id") as item,
        b."passed" as base_passed, c."passed" as candidate_passed,
        (select avg((e.value ->> 'score')::numeric) from jsonb_each(b."scores") e) as base_score, (select avg((e.value ->> 'score')::numeric) from jsonb_each(c."scores") e) as candidate_score,
        b."output" as base_output, c."output" as candidate_output
      from (select * from "better_supabase"."eval_results" where "run_id" = compare_eval_runs.base) b
      full join (select * from "better_supabase"."eval_results" where "run_id" = compare_eval_runs.candidate) c on c."item_id" = b."item_id"
    ), tagged as (
      select j.*, case
        when j.base_passed is null or j.candidate_passed is null then 'missing'
        when j.base_passed and not j.candidate_passed then 'regression'
        when not j.base_passed and j.candidate_passed then 'improvement'
        when compare_eval_runs.score_drop is not null and j.base_score - j.candidate_score > compare_eval_runs.score_drop then 'regression'
        when compare_eval_runs.score_drop is not null and j.candidate_score - j.base_score > compare_eval_runs.score_drop then 'improvement'
        else 'unchanged' end as kind
      from joined j
    )
    select jsonb_build_object(
      'base', v_base_summary,
      'candidate', v_candidate_summary,
      'mismatches', v_mismatches,
      'pass_rate_delta', round(coalesce((v_candidate_summary ->> 'passRate')::numeric, 0) - coalesce((v_base_summary ->> 'passRate')::numeric, 0), 4),
      'regressions', coalesce(jsonb_agg(jsonb_build_object('item_id', t.item, 'base_score', t.base_score, 'candidate_score', t.candidate_score, 'base_output', t.base_output, 'candidate_output', t.candidate_output) order by t.item) filter (where t.kind = 'regression'), '[]'::jsonb),
      'improvements', coalesce(jsonb_agg(jsonb_build_object('item_id', t.item, 'base_score', t.base_score, 'candidate_score', t.candidate_score) order by t.item) filter (where t.kind = 'improvement'), '[]'::jsonb),
      'unchanged', count(*) filter (where t.kind = 'unchanged'),
      'missing', count(*) filter (where t.kind = 'missing')
    )
    from tagged t
  );
end;
$$;
revoke execute on function "better_supabase"."compare_eval_runs"(uuid, uuid, numeric, boolean) from public, anon, authenticated;
grant execute on function "better_supabase"."compare_eval_runs"(uuid, uuid, numeric, boolean) to service_role;

-- How well a scorer agrees with people, one row per check. scorer_hash is the
-- hash of the whole scorer description, so a changed rubric, threshold or judge
-- model starts without one.
create table "better_supabase"."eval_calibrations" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid,
  "scorer" jsonb not null constraint bsb_eval_calibrations_scorer_check check (jsonb_typeof("scorer") = 'object'),
  "scorer_hash" text not null,
  "items" integer not null constraint bsb_eval_calibrations_items_check check ("items" >= 1),
  "agreed" integer not null constraint bsb_eval_calibrations_check check ("agreed" >= 0 and "agreed" <= "items"),
  "false_passes" integer not null constraint bsb_eval_calibrations_false_passes_check check ("false_passes" >= 0),
  "false_fails" integer not null constraint bsb_eval_calibrations_false_fails_check check ("false_fails" >= 0),
  "agreement_bps" integer not null constraint bsb_eval_calibrations_agreement_bps_check check ("agreement_bps" >= 0 and "agreement_bps" <= 10000),
  "created_at" timestamptz not null default now()
);
create index "eval_calibrations_scorer_idx" on "better_supabase"."eval_calibrations" ("tenant_id", "scorer_hash", "created_at" desc);
alter table "better_supabase"."eval_calibrations" enable row level security;
revoke all on "better_supabase"."eval_calibrations" from public, anon, authenticated;
grant all on "better_supabase"."eval_calibrations" to service_role;

-- A monitor scores sample_bps of the finished ai-chat runs. It keeps no prompt
-- and no answer: the run holds those, under that chat's own access and
-- retention.
create table "better_supabase"."eval_monitors" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid,
  "name" text not null constraint bsb_eval_monitors_name_check check ("name" ~ '^[a-z0-9][a-z0-9_.:/-]{0,127}$'),
  "agent_id" text,
  "sample_bps" integer not null constraint bsb_eval_monitors_sample_bps_check check ("sample_bps" >= 1 and "sample_bps" <= 10000),
  "scorers" jsonb not null constraint bsb_eval_monitors_scorers_check check (jsonb_typeof("scorers") = 'array'),
  "alert_below_bps" integer constraint bsb_eval_monitors_alert_below_bps_check check ("alert_below_bps" >= 1 and "alert_below_bps" <= 10000),
  "window_size" integer not null default 100 constraint bsb_eval_monitors_window_size_check check ("window_size" >= 20 and "window_size" <= 1000),
  "enabled" boolean not null default true,
  "notified_status" text not null default 'ok' constraint bsb_eval_monitors_notified_status_check check ("notified_status" in ('ok', 'failing')),
  "created_at" timestamptz not null default now()
);
create unique index "bsb_eval_monitors_key" on "better_supabase"."eval_monitors" ((coalesce("tenant_id"::text, '')), "name");
create index "eval_monitors_tenant_idx" on "better_supabase"."eval_monitors" ("tenant_id");
alter table "better_supabase"."eval_monitors" enable row level security;
revoke all on "better_supabase"."eval_monitors" from public, anon, authenticated;
grant all on "better_supabase"."eval_monitors" to service_role;

create table "better_supabase"."eval_monitor_scores" (
  "monitor_id" uuid not null references "better_supabase"."eval_monitors" ("id") on delete cascade,
  "run_id" uuid not null,
  "scores" jsonb not null default '{}'::jsonb constraint bsb_eval_monitor_scores_scores_check check (jsonb_typeof("scores") = 'object'),
  "passed" boolean not null,
  "error" text,
  "created_at" timestamptz not null default now(),
  primary key ("monitor_id", "run_id")
);
create index "eval_monitor_scores_recent_idx" on "better_supabase"."eval_monitor_scores" ("monitor_id", "created_at" desc);
alter table "better_supabase"."eval_monitor_scores" enable row level security;
revoke all on "better_supabase"."eval_monitor_scores" from public, anon, authenticated;
grant all on "better_supabase"."eval_monitor_scores" to service_role;

-- Stores how a scorer did against human labels. labels is an array of objects
-- with expected (the person's verdict) and actual (the scorer's).
create or replace function "better_supabase"."record_eval_calibration"(scorer jsonb, labels jsonb, tenant uuid default null)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."eval_calibrations"%rowtype;
  v_items integer;
  v_false_passes integer;
  v_false_fails integer;
begin
  if jsonb_typeof(record_eval_calibration.scorer) is distinct from 'object' or jsonb_typeof(record_eval_calibration.labels) is distinct from 'array' then
    raise exception 'scorer must be a JSON object and labels a JSON array' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  if exists (
    select 1 from jsonb_array_elements(record_eval_calibration.labels) e
    where jsonb_typeof(e.value -> 'expected') is distinct from 'boolean' or jsonb_typeof(e.value -> 'actual') is distinct from 'boolean'
  ) or jsonb_array_length(record_eval_calibration.labels) = 0 then
    raise exception 'every label needs an expected and an actual verdict' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  select count(*),
    count(*) filter (where e.value -> 'actual' = 'true'::jsonb and e.value -> 'expected' = 'false'::jsonb),
    count(*) filter (where e.value -> 'actual' = 'false'::jsonb and e.value -> 'expected' = 'true'::jsonb)
  into v_items, v_false_passes, v_false_fails
  from jsonb_array_elements(record_eval_calibration.labels) e;
  insert into "better_supabase"."eval_calibrations" ("tenant_id", "scorer", "scorer_hash", "items", "agreed", "false_passes", "false_fails", "agreement_bps")
  values (record_eval_calibration.tenant, record_eval_calibration.scorer, encode(extensions.digest(record_eval_calibration.scorer::text, 'sha256'), 'hex'),
    v_items, v_items - v_false_passes - v_false_fails, v_false_passes, v_false_fails,
    floor((v_items - v_false_passes - v_false_fails) * 10000.0 / v_items)::integer)
  returning * into v_row;
  return jsonb_build_object('id', v_row."id", 'tenant_id', v_row."tenant_id", 'scorer', v_row."scorer", 'scorer_hash', v_row."scorer_hash", 'items', v_row."items", 'agreed', v_row."agreed", 'false_passes', v_row."false_passes", 'false_fails', v_row."false_fails", 'agreement_bps', v_row."agreement_bps", 'created_at', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."record_eval_calibration"(jsonb, jsonb, uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."record_eval_calibration"(jsonb, jsonb, uuid) to service_role;

-- The latest calibration of exactly this scorer that a tenant may use: its own
-- or the system's. Null when there is none.
create or replace function "better_supabase"."get_eval_calibration"(scorer jsonb, tenant uuid default null)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."eval_calibrations"%rowtype;
begin
  select x.* into v_row from "better_supabase"."eval_calibrations" x
  where x."scorer_hash" = encode(extensions.digest(get_eval_calibration.scorer::text, 'sha256'), 'hex')
    and (x."tenant_id" is null or x."tenant_id" = get_eval_calibration.tenant)
  order by x."created_at" desc limit 1;
  if not found then
    return null;
  end if;
  return jsonb_build_object('id', v_row."id", 'tenant_id', v_row."tenant_id", 'scorer', v_row."scorer", 'scorer_hash', v_row."scorer_hash", 'items', v_row."items", 'agreed', v_row."agreed", 'false_passes', v_row."false_passes", 'false_fails', v_row."false_fails", 'agreement_bps', v_row."agreement_bps", 'created_at', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."get_eval_calibration"(jsonb, uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."get_eval_calibration"(jsonb, uuid) to service_role;

-- Creates a monitor for a tenant's runs (every tenant's without one), or
-- changes the one with that name. A new threshold or scorer keeps its scores.
create or replace function "better_supabase"."upsert_eval_monitor"(name text, sample_bps integer, scorers jsonb, tenant uuid default null, agent text default null, alert_below_bps integer default null, window_size integer default 100, enabled boolean default true, calibration jsonb default null)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."eval_monitors"%rowtype;
begin
  if jsonb_typeof(upsert_eval_monitor.scorers) is distinct from 'array' or jsonb_array_length(upsert_eval_monitor.scorers) = 0 then
    raise exception 'scorers must be a JSON array with a scorer' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  if exists (
    select 1 from jsonb_array_elements(upsert_eval_monitor.scorers) e
    where e.value ->> 'kind' = 'llm_judge' and coalesce(e.value ->> 'judgeModel', '') = ''
  ) then
    raise exception 'An llm_judge scorer needs a judgeModel' using errcode = '22023', hint = 'AI_EVAL_JUDGE_INVALID';
  end if;
  if upsert_eval_monitor.calibration is not null then
    if jsonb_typeof(upsert_eval_monitor.calibration) <> 'object' or jsonb_typeof(upsert_eval_monitor.calibration -> 'minAgreementBps') is distinct from 'number' then
      raise exception 'calibration needs a minAgreementBps' using errcode = '22023', hint = 'AI_EVAL_INVALID';
    end if;
    if exists (
      select 1 from jsonb_array_elements(upsert_eval_monitor.scorers) e
      where e.value ->> 'kind' = 'llm_judge' and not exists (
        select 1 from (
          select k."agreement_bps" as agreement, k."items" as labelled
          from "better_supabase"."eval_calibrations" k
          where k."scorer_hash" = encode(extensions.digest(e.value::text, 'sha256'), 'hex')
            and (k."tenant_id" is null or k."tenant_id" = upsert_eval_monitor.tenant)
          order by k."created_at" desc limit 1
        ) latest
        where latest.agreement >= (upsert_eval_monitor.calibration ->> 'minAgreementBps')::numeric
          and latest.labelled >= coalesce((upsert_eval_monitor.calibration ->> 'minItems')::numeric, 20)
      )
    ) then
      raise exception 'An llm_judge scorer has no calibration that meets the requirement' using errcode = '22023', hint = 'AI_EVAL_JUDGE_UNCALIBRATED';
    end if;
  end if;
  insert into "better_supabase"."eval_monitors" ("tenant_id", "name", "agent_id", "sample_bps", "scorers", "alert_below_bps", "window_size", "enabled")
  values (upsert_eval_monitor.tenant, upsert_eval_monitor.name, upsert_eval_monitor.agent, upsert_eval_monitor.sample_bps, upsert_eval_monitor.scorers, upsert_eval_monitor.alert_below_bps, coalesce(upsert_eval_monitor.window_size, 100), coalesce(upsert_eval_monitor.enabled, true))
  on conflict ((coalesce("tenant_id"::text, '')), "name") do update set
    "agent_id" = excluded."agent_id", "sample_bps" = excluded."sample_bps", "scorers" = excluded."scorers",
    "alert_below_bps" = excluded."alert_below_bps", "window_size" = excluded."window_size", "enabled" = excluded."enabled"
  returning * into v_row;
  return jsonb_build_object('id', v_row."id", 'tenant_id', v_row."tenant_id", 'name', v_row."name", 'agent_id', v_row."agent_id", 'sample_bps', v_row."sample_bps", 'scorers', v_row."scorers", 'alert_below_bps', v_row."alert_below_bps", 'window_size', v_row."window_size", 'enabled', v_row."enabled", 'notified_status', v_row."notified_status", 'created_at', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."upsert_eval_monitor"(text, integer, jsonb, uuid, text, integer, integer, boolean, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."upsert_eval_monitor"(text, integer, jsonb, uuid, text, integer, integer, boolean, jsonb) to service_role;

create or replace function "better_supabase"."get_eval_monitor"(monitor uuid)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."eval_monitors"%rowtype;
begin
  select x.* into v_row from "better_supabase"."eval_monitors" x where x."id" = get_eval_monitor.monitor;
  if not found then
    return null;
  end if;
  return jsonb_build_object('id', v_row."id", 'tenant_id', v_row."tenant_id", 'name', v_row."name", 'agent_id', v_row."agent_id", 'sample_bps', v_row."sample_bps", 'scorers', v_row."scorers", 'alert_below_bps', v_row."alert_below_bps", 'window_size', v_row."window_size", 'enabled', v_row."enabled", 'notified_status', v_row."notified_status", 'created_at', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."get_eval_monitor"(uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."get_eval_monitor"(uuid) to service_role;

-- A tenant's monitors (the system's without one), by name.
create or replace function "better_supabase"."list_eval_monitors"(tenant uuid default null, max_rows integer default 200)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_column
begin
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', p."id", 'tenant_id', p."tenant_id", 'name', p."name", 'agent_id', p."agent_id", 'sample_bps', p."sample_bps", 'scorers', p."scorers", 'alert_below_bps', p."alert_below_bps", 'window_size', p."window_size", 'enabled', p."enabled", 'notified_status', p."notified_status", 'created_at', p."created_at") order by p."name", p."id"), '[]'::jsonb)
    from (
      select x.* from "better_supabase"."eval_monitors" x
      where coalesce(x."tenant_id"::text, '') = coalesce(list_eval_monitors.tenant::text, '')
      order by x."name", x."id"
      limit least(greatest(coalesce(list_eval_monitors.max_rows, 200), 1), 1000)
    ) p
  );
end;
$$;
revoke execute on function "better_supabase"."list_eval_monitors"(uuid, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."list_eval_monitors"(uuid, integer) to service_role;

-- Needs the ai-chat block with the parent of each message.
create or replace function "better_supabase"."list_eval_monitor_samples"(monitor uuid, max_rows integer default 50)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
begin
  raise exception 'list_eval_monitor_samples needs the ai-chat block' using errcode = '55000', hint = 'AI_EVAL_MONITOR_UNAVAILABLE';
end;
$$;
revoke execute on function "better_supabase"."list_eval_monitor_samples"(uuid, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."list_eval_monitor_samples"(uuid, integer) to service_role;

-- Stores the scores of one run. A retry replaces them. The run passes when
-- there is no error and every scorer passed.
create or replace function "better_supabase"."record_eval_monitor_score"(monitor uuid, run uuid, scores jsonb default '{}'::jsonb, error text default null)
returns void
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_scores jsonb := coalesce(record_eval_monitor_score.scores, '{}'::jsonb);
begin
  if not exists (select 1 from "better_supabase"."eval_monitors" x where x."id" = record_eval_monitor_score.monitor) then
    raise exception 'No eval monitor %', record_eval_monitor_score.monitor using errcode = 'P0002', hint = 'AI_EVAL_MONITOR_NOT_FOUND';
  end if;
  if jsonb_typeof(v_scores) <> 'object' then
    raise exception 'scores must be a JSON object' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  insert into "better_supabase"."eval_monitor_scores" ("monitor_id", "run_id", "scores", "passed", "error")
  values (record_eval_monitor_score.monitor, record_eval_monitor_score.run, v_scores,
    record_eval_monitor_score.error is null and not exists (select 1 from jsonb_each(v_scores) e where (e.value ->> 'passed') is distinct from 'true'),
    record_eval_monitor_score.error)
  on conflict ("monitor_id", "run_id") do update set
    "scores" = excluded."scores", "passed" = excluded."passed", "error" = excluded."error";
end;
$$;
revoke execute on function "better_supabase"."record_eval_monitor_score"(uuid, uuid, jsonb, text) from public, anon, authenticated;
grant execute on function "better_supabase"."record_eval_monitor_score"(uuid, uuid, jsonb, text) to service_role;

-- The pass rate over a monitor's latest window_size scored runs. A run whose
-- scoring failed counts as errored and not toward the rate. status is pending
-- below 20 scores, failing under alert_below_bps and ok otherwise.
create or replace function "better_supabase"."get_eval_monitor_health"(monitor uuid)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_monitor "better_supabase"."eval_monitors"%rowtype;
  v_scored integer;
  v_passed integer;
  v_errored integer;
  v_rate integer;
begin
  select x.* into v_monitor from "better_supabase"."eval_monitors" x where x."id" = get_eval_monitor_health.monitor;
  if not found then
    raise exception 'No eval monitor %', get_eval_monitor_health.monitor using errcode = 'P0002', hint = 'AI_EVAL_MONITOR_NOT_FOUND';
  end if;
  select count(*) filter (where w."error" is null), count(*) filter (where w."passed"), count(*) filter (where w."error" is not null)
  into v_scored, v_passed, v_errored
  from (
    select x.* from "better_supabase"."eval_monitor_scores" x where x."monitor_id" = v_monitor."id"
    order by x."created_at" desc limit v_monitor."window_size"
  ) w;
  v_rate := case when v_scored > 0 then floor(v_passed * 10000.0 / v_scored)::integer end;
  return jsonb_build_object(
    'scored', v_scored,
    'passed', v_passed,
    'errored', v_errored,
    'pass_rate_bps', v_rate,
    'status', case
      when v_scored < 20 then 'pending'
      when v_monitor."alert_below_bps" is not null and v_rate < v_monitor."alert_below_bps" then 'failing'
      else 'ok' end,
    'notified_status', v_monitor."notified_status"
  );
end;
$$;
revoke execute on function "better_supabase"."get_eval_monitor_health"(uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."get_eval_monitor_health"(uuid) to service_role;

-- Records that people were told about a monitor's status, so a job that was
-- stopped before it could tell them tries again.
create or replace function "better_supabase"."acknowledge_eval_monitor_status"(monitor uuid, status text)
returns void
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
begin
  if acknowledge_eval_monitor_status.status not in ('ok', 'failing') then
    raise exception 'status must be ok or failing' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  update "better_supabase"."eval_monitors" x set "notified_status" = acknowledge_eval_monitor_status.status
  where x."id" = acknowledge_eval_monitor_status.monitor;
  if not found then
    raise exception 'No eval monitor %', acknowledge_eval_monitor_status.monitor using errcode = 'P0002', hint = 'AI_EVAL_MONITOR_NOT_FOUND';
  end if;
end;
$$;
revoke execute on function "better_supabase"."acknowledge_eval_monitor_status"(uuid, text) from public, anon, authenticated;
grant execute on function "better_supabase"."acknowledge_eval_monitor_status"(uuid, text) to service_role;

-- ==== alone: data supabase/better-supabase-data/900_better_supabase_182_ai_evals.sql
-- better-supabase module: ai-evals
-- @bsb-block-data ai-evals
-- @bsb-hash sha256:897a6593f7fe28e47e0970dc6530a04a5c0600f6d6d4131e3fcad3d00556f8be
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('ai-evals', 3, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== with every module: schema supabase/schemas/900_better_supabase_182_ai_evals.sql
-- better-supabase module: ai-evals
-- @bsb-block ai-evals@3 managed
-- @bsb-hash sha256:8f667051dfa4be28ddadfdda87f8948a52a454b4da9933caca81b0d3c11b8b0e
-- Evaluation datasets of inputs and expected outputs (imported or taken from rated ai-chat replies), runs against a prompt version and model, a score per scorer and item, and a regression compare between two runs. A judge is calibrated against human labels, and a monitor scores a sample of finished ai-chat runs. Only the service role reads and writes them.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Evaluation datasets and runs. A dataset holds items (an input and, when
-- known, the expected output); a run replays the items against one prompt
-- version and model and keeps a score per scorer for each item. Inputs and
-- outputs can hold user content, so only the service role reads and writes
-- them.
create table "better_supabase"."eval_datasets" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid,
  "name" text not null constraint bsb_eval_datasets_name_check check ("name" ~ '^[a-z0-9][a-z0-9_.:/-]{0,127}$'),
  "description" text constraint bsb_eval_datasets_description_check check (length("description") <= 2000),
  "created_at" timestamptz not null default now()
);
create unique index "bsb_eval_datasets_key" on "better_supabase"."eval_datasets" ((coalesce("tenant_id"::text, '')), "name");
alter table "better_supabase"."eval_datasets" enable row level security;
revoke all on "better_supabase"."eval_datasets" from public, anon, authenticated;
grant all on "better_supabase"."eval_datasets" to service_role;

create table "better_supabase"."eval_items" (
  "id" uuid primary key default gen_random_uuid(),
  "dataset_id" uuid not null references "better_supabase"."eval_datasets" ("id") on delete cascade,
  "input" jsonb not null,
  "expected" jsonb,
  "metadata" jsonb not null default '{}'::jsonb constraint bsb_eval_items_metadata_check check (jsonb_typeof("metadata") = 'object'),
  "source_chat_id" text,
  "source_message_id" text,
  "split" text not null default 'main' constraint bsb_eval_items_split_check check ("split" in ('main', 'holdout')),
  "created_at" timestamptz not null default now()
);
create index "eval_items_dataset_idx" on "better_supabase"."eval_items" ("dataset_id", "id");
create unique index "bsb_eval_items_source_key" on "better_supabase"."eval_items" ("dataset_id", "source_chat_id", "source_message_id") where "source_chat_id" is not null;
alter table "better_supabase"."eval_items" enable row level security;
revoke all on "better_supabase"."eval_items" from public, anon, authenticated;
grant all on "better_supabase"."eval_items" to service_role;

create table "better_supabase"."eval_runs" (
  "id" uuid primary key default gen_random_uuid(),
  "dataset_id" uuid not null references "better_supabase"."eval_datasets" ("id") on delete cascade,
  "tenant_id" uuid,
  "prompt_name" text not null,
  "prompt_version" integer not null constraint bsb_eval_runs_prompt_version_check check ("prompt_version" >= 1),
  "model" text not null,
  "config" jsonb not null default '{}'::jsonb constraint bsb_eval_runs_config_check check (jsonb_typeof("config") = 'object'),
  "scorers" jsonb not null default '[]'::jsonb constraint bsb_eval_runs_scorers_check check (jsonb_typeof("scorers") = 'array'),
  "scorer_hash" text,
  "split" text not null default 'main' constraint bsb_eval_runs_split_check check ("split" in ('main', 'holdout')),
  "status" text not null default 'running' constraint bsb_eval_runs_status_check check ("status" in ('running', 'completed', 'failed', 'cancelled')),
  "summary" jsonb,
  "created_at" timestamptz not null default now(),
  "finished_at" timestamptz
);
create index "eval_runs_dataset_idx" on "better_supabase"."eval_runs" ("dataset_id", "created_at" desc);
alter table "better_supabase"."eval_runs" enable row level security;
revoke all on "better_supabase"."eval_runs" from public, anon, authenticated;
grant all on "better_supabase"."eval_runs" to service_role;

create table "better_supabase"."eval_results" (
  "run_id" uuid not null references "better_supabase"."eval_runs" ("id") on delete cascade,
  "item_id" uuid not null references "better_supabase"."eval_items" ("id") on delete cascade,
  "output" text,
  "scores" jsonb not null default '{}'::jsonb constraint bsb_eval_results_scores_check check (jsonb_typeof("scores") = 'object'),
  "passed" boolean not null,
  "error" text,
  "latency_ms" integer constraint bsb_eval_results_latency_ms_check check ("latency_ms" >= 0),
  "created_at" timestamptz not null default now(),
  primary key ("run_id", "item_id")
);
create index "eval_results_item_idx" on "better_supabase"."eval_results" ("item_id");
alter table "better_supabase"."eval_results" enable row level security;
revoke all on "better_supabase"."eval_results" from public, anon, authenticated;
grant all on "better_supabase"."eval_results" to service_role;

-- Creates a dataset, or returns the one with that name for the tenant.
create or replace function "better_supabase"."create_eval_dataset"(name text, tenant uuid default null, description text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."eval_datasets"%rowtype;
begin
  insert into "better_supabase"."eval_datasets" ("tenant_id", "name", "description")
  values (create_eval_dataset.tenant, create_eval_dataset.name, create_eval_dataset.description)
  on conflict ((coalesce("tenant_id"::text, '')), "name") do update set
    "description" = coalesce(excluded."description", "better_supabase"."eval_datasets"."description")
  returning * into v_row;
  return jsonb_build_object('id', v_row."id", 'tenant_id', v_row."tenant_id", 'name', v_row."name", 'description', v_row."description", 'created_at', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."create_eval_dataset"(text, uuid, text) from public, anon, authenticated;
grant execute on function "better_supabase"."create_eval_dataset"(text, uuid, text) to service_role;

-- The dataset with that id, or null. The service role's caller compares its
-- tenant with the dataset's before it touches the items. It runs as invoker:
-- only the service role may call it, and the service role reads the table.
create or replace function "better_supabase"."get_eval_dataset"(dataset uuid)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."eval_datasets"%rowtype;
begin
  select x.* into v_row from "better_supabase"."eval_datasets" x where x."id" = get_eval_dataset.dataset;
  if not found then
    return null;
  end if;
  return jsonb_build_object('id', v_row."id", 'tenant_id', v_row."tenant_id", 'name', v_row."name", 'description', v_row."description", 'created_at', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."get_eval_dataset"(uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."get_eval_dataset"(uuid) to service_role;

-- One page of a tenant's datasets (the system's when tenant is null), in name
-- order, each with its item count, run count and the time of its latest run.
-- after is the last name of the previous page. It runs as invoker for the same
-- reason as get_eval_dataset.
create or replace function "better_supabase"."list_eval_datasets"(tenant uuid default null, after text default null, max_rows integer default 50)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_size integer := least(greatest(coalesce(list_eval_datasets.max_rows, 50), 1), 200);
  v_items jsonb;
  v_more boolean;
begin
  select coalesce(jsonb_agg(n.item order by n.name), '[]'::jsonb) into v_items
  from (
    select x."name" as name, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'name', x."name", 'description', x."description", 'created_at', x."created_at") || jsonb_build_object(
      'item_count', (select count(*) from "better_supabase"."eval_items" i where i."dataset_id" = x."id"),
      'run_count', (select count(*) from "better_supabase"."eval_runs" r where r."dataset_id" = x."id"),
      'last_run_at', (select max(r."created_at") from "better_supabase"."eval_runs" r where r."dataset_id" = x."id")
    ) as item
    from "better_supabase"."eval_datasets" x
    where coalesce(x."tenant_id"::text, '') = coalesce(list_eval_datasets.tenant::text, '')
      and (list_eval_datasets.after is null or x."name" > list_eval_datasets.after)
    order by x."name"
    limit v_size + 1
  ) n;
  v_more := jsonb_array_length(v_items) > v_size;
  if v_more then
    v_items := v_items - v_size;
  end if;
  return jsonb_build_object(
    'items', v_items,
    'hasMore', v_more,
    'nextCursor', case when v_more then jsonb_build_array(v_items -> (v_size - 1) ->> 'name') else null end
  );
end;
$$;
revoke execute on function "better_supabase"."list_eval_datasets"(uuid, text, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."list_eval_datasets"(uuid, text, integer) to service_role;

-- A tenant's datasets (the system's when tenant is null) as a keyset page (ADR
-- 1077), by name, each with its item count, run count and latest run. filters
-- is { id (a uuid or a list), search (name), sort (name, createdAt,
-- lastRunAt), direction, facet, count, limit, after, paged, total,
-- totalCap }. It runs as invoker: only the service role calls it.
create or replace function "better_supabase"."page_eval_datasets"(tenant uuid default null, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_eval_datasets.filters, '{}'::jsonb);
  v_search text := case when nullif(trim(v_filters ->> 'search'), '') is null then null
    else '%' || replace(replace(replace(trim(v_filters ->> 'search'), '\', '\\'), '%', '\%'), '_', '\_') || '%' end;
  v_limit integer := least(greatest(coalesce((v_filters ->> 'limit')::integer, 50), 1), 200);
  v_after jsonb := v_filters -> 'after';
  v_paged boolean := coalesce((v_filters ->> 'paged')::boolean, false);
  v_total_cap integer := least(greatest(coalesce((v_filters ->> 'totalCap')::integer, 10000), 1), 100000);
  v_items jsonb;
  v_more boolean;
  v_next jsonb;
  v_total integer;
  v_sort text := nullif(v_filters ->> 'sort', '');
  v_dir text := nullif(v_filters ->> 'direction', '');
  v_facet text := nullif(v_filters ->> 'facet', '');
  v_count boolean := coalesce((v_filters ->> 'count')::boolean, false);
  v_result jsonb;
begin
  if exists (
      select 1
      from jsonb_array_elements_text(
        case
          when jsonb_typeof(v_filters -> 'id') = 'array' then v_filters -> 'id'
          when jsonb_typeof(v_filters -> 'id') in ('string', 'number') then jsonb_build_array(v_filters -> 'id')
          else '[]'::jsonb
        end
      ) s
      where s !~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$'
    ) then
    raise exception 'id is a uuid' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  if v_count then
    select count(*) into v_total from (
      select 1 from "better_supabase"."eval_datasets" x
      where coalesce(x."tenant_id"::text, '') = coalesce(page_eval_datasets.tenant::text, '')
        and (
      not (
        v_filters -> 'id' is not null
        and jsonb_typeof(v_filters -> 'id') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'id') = 'array'
          and jsonb_array_length(v_filters -> 'id') = 0
        )
      )
      or x."id" = any((case
        when jsonb_typeof(v_filters -> 'id') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'id'))
        else array[v_filters ->> 'id']
      end)::uuid[])
    )
        and (v_search is null or x."name" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('name', 'createdAt', 'lastRunAt') then
    raise exception 'sort is one of name, createdAt, lastRunAt' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'name', x."name", 'description', x."description", 'created_at', x."created_at") || jsonb_build_object(
      'item_count', (select count(*) from "better_supabase"."eval_items" i where i."dataset_id" = x."id"),
      'run_count', (select count(*) from "better_supabase"."eval_runs" y where y."dataset_id" = x."id"),
      'last_run_at', (select max(y."created_at") from "better_supabase"."eval_runs" y where y."dataset_id" = x."id")
    ) as j, jsonb_build_array((x."name")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."eval_datasets" x
      where coalesce(x."tenant_id"::text, '') = coalesce(page_eval_datasets.tenant::text, '')
        and (
      not (
        v_filters -> 'id' is not null
        and jsonb_typeof(v_filters -> 'id') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'id') = 'array'
          and jsonb_array_length(v_filters -> 'id') = 0
        )
      )
      or x."id" = any((case
        when jsonb_typeof(v_filters -> 'id') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'id'))
        else array[v_filters ->> 'id']
      end)::uuid[])
    )
        and (v_search is null or x."name" ilike v_search)
        and (v_after is null or (x."name", x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by x."name" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'name', x."name", 'description', x."description", 'created_at', x."created_at") || jsonb_build_object(
      'item_count', (select count(*) from "better_supabase"."eval_items" i where i."dataset_id" = x."id"),
      'run_count', (select count(*) from "better_supabase"."eval_runs" y where y."dataset_id" = x."id"),
      'last_run_at', (select max(y."created_at") from "better_supabase"."eval_runs" y where y."dataset_id" = x."id")
    ) as j, jsonb_build_array((x."name")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."eval_datasets" x
      where coalesce(x."tenant_id"::text, '') = coalesce(page_eval_datasets.tenant::text, '')
        and (
      not (
        v_filters -> 'id' is not null
        and jsonb_typeof(v_filters -> 'id') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'id') = 'array'
          and jsonb_array_length(v_filters -> 'id') = 0
        )
      )
      or x."id" = any((case
        when jsonb_typeof(v_filters -> 'id') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'id'))
        else array[v_filters ->> 'id']
      end)::uuid[])
    )
        and (v_search is null or x."name" ilike v_search)
        and (v_after is null or (
          x."name" <= (v_after ->> 0)::text
          and (
            (x."name" < (v_after ->> 0)::text)
            or (x."name" = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."name" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'name', x."name", 'description', x."description", 'created_at', x."created_at") || jsonb_build_object(
      'item_count', (select count(*) from "better_supabase"."eval_items" i where i."dataset_id" = x."id"),
      'run_count', (select count(*) from "better_supabase"."eval_runs" y where y."dataset_id" = x."id"),
      'last_run_at', (select max(y."created_at") from "better_supabase"."eval_runs" y where y."dataset_id" = x."id")
    ) as j, jsonb_build_array((x."name")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."eval_datasets" x
      where coalesce(x."tenant_id"::text, '') = coalesce(page_eval_datasets.tenant::text, '')
        and (
      not (
        v_filters -> 'id' is not null
        and jsonb_typeof(v_filters -> 'id') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'id') = 'array'
          and jsonb_array_length(v_filters -> 'id') = 0
        )
      )
      or x."id" = any((case
        when jsonb_typeof(v_filters -> 'id') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'id'))
        else array[v_filters ->> 'id']
      end)::uuid[])
    )
        and (v_search is null or x."name" ilike v_search)
        and (v_after is null or (x."name", x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by x."name" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'name', x."name", 'description', x."description", 'created_at', x."created_at") || jsonb_build_object(
      'item_count', (select count(*) from "better_supabase"."eval_items" i where i."dataset_id" = x."id"),
      'run_count', (select count(*) from "better_supabase"."eval_runs" y where y."dataset_id" = x."id"),
      'last_run_at', (select max(y."created_at") from "better_supabase"."eval_runs" y where y."dataset_id" = x."id")
    ) as j, jsonb_build_array((x."name")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."eval_datasets" x
      where coalesce(x."tenant_id"::text, '') = coalesce(page_eval_datasets.tenant::text, '')
        and (
      not (
        v_filters -> 'id' is not null
        and jsonb_typeof(v_filters -> 'id') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'id') = 'array'
          and jsonb_array_length(v_filters -> 'id') = 0
        )
      )
      or x."id" = any((case
        when jsonb_typeof(v_filters -> 'id') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'id'))
        else array[v_filters ->> 'id']
      end)::uuid[])
    )
        and (v_search is null or x."name" ilike v_search)
        and (v_after is null or (
          x."name" <= (v_after ->> 0)::text
          and (
            (x."name" < (v_after ->> 0)::text)
            or (x."name" = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."name" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'name', x."name", 'description', x."description", 'created_at', x."created_at") || jsonb_build_object(
      'item_count', (select count(*) from "better_supabase"."eval_items" i where i."dataset_id" = x."id"),
      'run_count', (select count(*) from "better_supabase"."eval_runs" y where y."dataset_id" = x."id"),
      'last_run_at', (select max(y."created_at") from "better_supabase"."eval_runs" y where y."dataset_id" = x."id")
    ) as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."eval_datasets" x
      where coalesce(x."tenant_id"::text, '') = coalesce(page_eval_datasets.tenant::text, '')
        and (
      not (
        v_filters -> 'id' is not null
        and jsonb_typeof(v_filters -> 'id') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'id') = 'array'
          and jsonb_array_length(v_filters -> 'id') = 0
        )
      )
      or x."id" = any((case
        when jsonb_typeof(v_filters -> 'id') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'id'))
        else array[v_filters ->> 'id']
      end)::uuid[])
    )
        and (v_search is null or x."name" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'name', x."name", 'description', x."description", 'created_at', x."created_at") || jsonb_build_object(
      'item_count', (select count(*) from "better_supabase"."eval_items" i where i."dataset_id" = x."id"),
      'run_count', (select count(*) from "better_supabase"."eval_runs" y where y."dataset_id" = x."id"),
      'last_run_at', (select max(y."created_at") from "better_supabase"."eval_runs" y where y."dataset_id" = x."id")
    ) as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."eval_datasets" x
      where coalesce(x."tenant_id"::text, '') = coalesce(page_eval_datasets.tenant::text, '')
        and (
      not (
        v_filters -> 'id' is not null
        and jsonb_typeof(v_filters -> 'id') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'id') = 'array'
          and jsonb_array_length(v_filters -> 'id') = 0
        )
      )
      or x."id" = any((case
        when jsonb_typeof(v_filters -> 'id') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'id'))
        else array[v_filters ->> 'id']
      end)::uuid[])
    )
        and (v_search is null or x."name" ilike v_search)
        and (v_after is null or (
          x."created_at" <= (v_after ->> 0)::timestamptz
          and (
            (x."created_at" < (v_after ->> 0)::timestamptz)
            or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'lastRunAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'name', x."name", 'description', x."description", 'created_at', x."created_at") || jsonb_build_object(
      'item_count', (select count(*) from "better_supabase"."eval_items" i where i."dataset_id" = x."id"),
      'run_count', (select count(*) from "better_supabase"."eval_runs" y where y."dataset_id" = x."id"),
      'last_run_at', (select max(y."created_at") from "better_supabase"."eval_runs" y where y."dataset_id" = x."id")
    ) as j, jsonb_build_array((coalesce((select max(y."created_at") from "better_supabase"."eval_runs" y where y."dataset_id" = x."id"), 'epoch'::timestamptz))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."eval_datasets" x
      where coalesce(x."tenant_id"::text, '') = coalesce(page_eval_datasets.tenant::text, '')
        and (
      not (
        v_filters -> 'id' is not null
        and jsonb_typeof(v_filters -> 'id') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'id') = 'array'
          and jsonb_array_length(v_filters -> 'id') = 0
        )
      )
      or x."id" = any((case
        when jsonb_typeof(v_filters -> 'id') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'id'))
        else array[v_filters ->> 'id']
      end)::uuid[])
    )
        and (v_search is null or x."name" ilike v_search)
        and (v_after is null or (coalesce((select max(y."created_at") from "better_supabase"."eval_runs" y where y."dataset_id" = x."id"), 'epoch'::timestamptz), x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by coalesce((select max(y."created_at") from "better_supabase"."eval_runs" y where y."dataset_id" = x."id"), 'epoch'::timestamptz) asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'lastRunAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'name', x."name", 'description', x."description", 'created_at', x."created_at") || jsonb_build_object(
      'item_count', (select count(*) from "better_supabase"."eval_items" i where i."dataset_id" = x."id"),
      'run_count', (select count(*) from "better_supabase"."eval_runs" y where y."dataset_id" = x."id"),
      'last_run_at', (select max(y."created_at") from "better_supabase"."eval_runs" y where y."dataset_id" = x."id")
    ) as j, jsonb_build_array((coalesce((select max(y."created_at") from "better_supabase"."eval_runs" y where y."dataset_id" = x."id"), 'epoch'::timestamptz))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."eval_datasets" x
      where coalesce(x."tenant_id"::text, '') = coalesce(page_eval_datasets.tenant::text, '')
        and (
      not (
        v_filters -> 'id' is not null
        and jsonb_typeof(v_filters -> 'id') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'id') = 'array'
          and jsonb_array_length(v_filters -> 'id') = 0
        )
      )
      or x."id" = any((case
        when jsonb_typeof(v_filters -> 'id') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'id'))
        else array[v_filters ->> 'id']
      end)::uuid[])
    )
        and (v_search is null or x."name" ilike v_search)
        and (v_after is null or (
          coalesce((select max(y."created_at") from "better_supabase"."eval_runs" y where y."dataset_id" = x."id"), 'epoch'::timestamptz) <= (v_after ->> 0)::timestamptz
          and (
            (coalesce((select max(y."created_at") from "better_supabase"."eval_runs" y where y."dataset_id" = x."id"), 'epoch'::timestamptz) < (v_after ->> 0)::timestamptz)
            or (coalesce((select max(y."created_at") from "better_supabase"."eval_runs" y where y."dataset_id" = x."id"), 'epoch'::timestamptz) = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by coalesce((select max(y."created_at") from "better_supabase"."eval_runs" y where y."dataset_id" = x."id"), 'epoch'::timestamptz) desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."eval_datasets" x
      where coalesce(x."tenant_id"::text, '') = coalesce(page_eval_datasets.tenant::text, '')
        and (
      not (
        v_filters -> 'id' is not null
        and jsonb_typeof(v_filters -> 'id') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'id') = 'array'
          and jsonb_array_length(v_filters -> 'id') = 0
        )
      )
      or x."id" = any((case
        when jsonb_typeof(v_filters -> 'id') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'id'))
        else array[v_filters ->> 'id']
      end)::uuid[])
    )
        and (v_search is null or x."name" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."page_eval_datasets"(uuid, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."page_eval_datasets"(uuid, jsonb) to service_role;

-- A tenant's runs (the system's when tenant is null) as a keyset page (ADR
-- 1077), newest first. filters is { datasetId (a uuid or a list), status,
-- model, promptName (a value or a list), search (prompt name, model), sort
-- (createdAt, finishedAt), direction, facet, count, limit, after,
-- paged, total, totalCap }.
create or replace function "better_supabase"."page_eval_runs"(tenant uuid default null, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_eval_runs.filters, '{}'::jsonb);
  v_search text := case when nullif(trim(v_filters ->> 'search'), '') is null then null
    else '%' || replace(replace(replace(trim(v_filters ->> 'search'), '\', '\\'), '%', '\%'), '_', '\_') || '%' end;
  v_limit integer := least(greatest(coalesce((v_filters ->> 'limit')::integer, 50), 1), 200);
  v_after jsonb := v_filters -> 'after';
  v_paged boolean := coalesce((v_filters ->> 'paged')::boolean, false);
  v_total_cap integer := least(greatest(coalesce((v_filters ->> 'totalCap')::integer, 10000), 1), 100000);
  v_items jsonb;
  v_more boolean;
  v_next jsonb;
  v_total integer;
  v_sort text := nullif(v_filters ->> 'sort', '');
  v_dir text := nullif(v_filters ->> 'direction', '');
  v_facet text := nullif(v_filters ->> 'facet', '');
  v_count boolean := coalesce((v_filters ->> 'count')::boolean, false);
  v_result jsonb;
begin
  if exists (
      select 1
      from jsonb_array_elements_text(
        case
          when jsonb_typeof(v_filters -> 'datasetId') = 'array' then v_filters -> 'datasetId'
          when jsonb_typeof(v_filters -> 'datasetId') in ('string', 'number') then jsonb_build_array(v_filters -> 'datasetId')
          else '[]'::jsonb
        end
      ) s
      where s !~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$'
    ) then
    raise exception 'datasetId is a uuid' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('status', 'model', 'promptName') then
      raise exception 'facet is one of status, model, promptName' using errcode = '22023', hint = 'AI_EVAL_INVALID';
    end if;
    with s as (
      select (case v_facet when 'status' then (x."status")::text when 'model' then (x."model")::text when 'promptName' then (x."prompt_name")::text end) as v
      from "better_supabase"."eval_runs" x
      where coalesce(x."tenant_id"::text, '') = coalesce(page_eval_runs.tenant::text, '')
        and (
      not (
        v_filters -> 'datasetId' is not null
        and jsonb_typeof(v_filters -> 'datasetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'datasetId') = 'array'
          and jsonb_array_length(v_filters -> 'datasetId') = 0
        )
      )
      or x."dataset_id" = any((case
        when jsonb_typeof(v_filters -> 'datasetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'datasetId'))
        else array[v_filters ->> 'datasetId']
      end)::uuid[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'model' is not null
        and jsonb_typeof(v_filters -> 'model') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'model') = 'array'
          and jsonb_array_length(v_filters -> 'model') = 0
        )
      )
      or (x."model")::text = any((case
        when jsonb_typeof(v_filters -> 'model') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'model'))
        else array[v_filters ->> 'model']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'promptName' is not null
        and jsonb_typeof(v_filters -> 'promptName') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'promptName') = 'array'
          and jsonb_array_length(v_filters -> 'promptName') = 0
        )
      )
      or (x."prompt_name")::text = any((case
        when jsonb_typeof(v_filters -> 'promptName') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'promptName'))
        else array[v_filters ->> 'promptName']
      end)::text[])
    )
        and (v_search is null or x."prompt_name" ilike v_search or x."model" ilike v_search)
      limit v_total_cap + 1
    )
    select jsonb_build_object('facet', v_facet, 'values', coalesce(jsonb_agg(jsonb_build_object('value', g.v, 'count', jsonb_build_object('value', g.n, 'exact', g.exact)) order by g.n desc, g.v), '[]'::jsonb))
    into v_result
    from (
      select s.v, count(*) as n, (select count(*) from s) <= v_total_cap as exact
      from s where s.v is not null group by s.v order by n desc, s.v limit 100
    ) g;
    return v_result;
  end if;
  if v_count then
    select count(*) into v_total from (
      select 1 from "better_supabase"."eval_runs" x
      where coalesce(x."tenant_id"::text, '') = coalesce(page_eval_runs.tenant::text, '')
        and (
      not (
        v_filters -> 'datasetId' is not null
        and jsonb_typeof(v_filters -> 'datasetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'datasetId') = 'array'
          and jsonb_array_length(v_filters -> 'datasetId') = 0
        )
      )
      or x."dataset_id" = any((case
        when jsonb_typeof(v_filters -> 'datasetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'datasetId'))
        else array[v_filters ->> 'datasetId']
      end)::uuid[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'model' is not null
        and jsonb_typeof(v_filters -> 'model') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'model') = 'array'
          and jsonb_array_length(v_filters -> 'model') = 0
        )
      )
      or (x."model")::text = any((case
        when jsonb_typeof(v_filters -> 'model') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'model'))
        else array[v_filters ->> 'model']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'promptName' is not null
        and jsonb_typeof(v_filters -> 'promptName') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'promptName') = 'array'
          and jsonb_array_length(v_filters -> 'promptName') = 0
        )
      )
      or (x."prompt_name")::text = any((case
        when jsonb_typeof(v_filters -> 'promptName') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'promptName'))
        else array[v_filters ->> 'promptName']
      end)::text[])
    )
        and (v_search is null or x."prompt_name" ilike v_search or x."model" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('createdAt', 'finishedAt') then
    raise exception 'sort is one of createdAt, finishedAt' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'dataset_id', x."dataset_id", 'tenant_id', x."tenant_id", 'prompt_name', x."prompt_name", 'prompt_version', x."prompt_version", 'model', x."model", 'config', x."config", 'scorers', x."scorers", 'scorer_hash', x."scorer_hash", 'split', x."split", 'status', x."status", 'summary', x."summary", 'created_at', x."created_at", 'finished_at', x."finished_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."eval_runs" x
      where coalesce(x."tenant_id"::text, '') = coalesce(page_eval_runs.tenant::text, '')
        and (
      not (
        v_filters -> 'datasetId' is not null
        and jsonb_typeof(v_filters -> 'datasetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'datasetId') = 'array'
          and jsonb_array_length(v_filters -> 'datasetId') = 0
        )
      )
      or x."dataset_id" = any((case
        when jsonb_typeof(v_filters -> 'datasetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'datasetId'))
        else array[v_filters ->> 'datasetId']
      end)::uuid[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'model' is not null
        and jsonb_typeof(v_filters -> 'model') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'model') = 'array'
          and jsonb_array_length(v_filters -> 'model') = 0
        )
      )
      or (x."model")::text = any((case
        when jsonb_typeof(v_filters -> 'model') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'model'))
        else array[v_filters ->> 'model']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'promptName' is not null
        and jsonb_typeof(v_filters -> 'promptName') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'promptName') = 'array'
          and jsonb_array_length(v_filters -> 'promptName') = 0
        )
      )
      or (x."prompt_name")::text = any((case
        when jsonb_typeof(v_filters -> 'promptName') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'promptName'))
        else array[v_filters ->> 'promptName']
      end)::text[])
    )
        and (v_search is null or x."prompt_name" ilike v_search or x."model" ilike v_search)
        and (v_after is null or (
          x."created_at" >= (v_after ->> 0)::timestamptz
          and (
            (x."created_at" > (v_after ->> 0)::timestamptz)
            or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by x."created_at" asc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'dataset_id', x."dataset_id", 'tenant_id', x."tenant_id", 'prompt_name', x."prompt_name", 'prompt_version', x."prompt_version", 'model', x."model", 'config', x."config", 'scorers', x."scorers", 'scorer_hash', x."scorer_hash", 'split', x."split", 'status', x."status", 'summary', x."summary", 'created_at', x."created_at", 'finished_at', x."finished_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."eval_runs" x
      where coalesce(x."tenant_id"::text, '') = coalesce(page_eval_runs.tenant::text, '')
        and (
      not (
        v_filters -> 'datasetId' is not null
        and jsonb_typeof(v_filters -> 'datasetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'datasetId') = 'array'
          and jsonb_array_length(v_filters -> 'datasetId') = 0
        )
      )
      or x."dataset_id" = any((case
        when jsonb_typeof(v_filters -> 'datasetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'datasetId'))
        else array[v_filters ->> 'datasetId']
      end)::uuid[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'model' is not null
        and jsonb_typeof(v_filters -> 'model') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'model') = 'array'
          and jsonb_array_length(v_filters -> 'model') = 0
        )
      )
      or (x."model")::text = any((case
        when jsonb_typeof(v_filters -> 'model') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'model'))
        else array[v_filters ->> 'model']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'promptName' is not null
        and jsonb_typeof(v_filters -> 'promptName') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'promptName') = 'array'
          and jsonb_array_length(v_filters -> 'promptName') = 0
        )
      )
      or (x."prompt_name")::text = any((case
        when jsonb_typeof(v_filters -> 'promptName') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'promptName'))
        else array[v_filters ->> 'promptName']
      end)::text[])
    )
        and (v_search is null or x."prompt_name" ilike v_search or x."model" ilike v_search)
        and (v_after is null or (x."created_at", x."id") < ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" desc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'dataset_id', x."dataset_id", 'tenant_id', x."tenant_id", 'prompt_name', x."prompt_name", 'prompt_version', x."prompt_version", 'model', x."model", 'config', x."config", 'scorers', x."scorers", 'scorer_hash', x."scorer_hash", 'split', x."split", 'status', x."status", 'summary', x."summary", 'created_at', x."created_at", 'finished_at', x."finished_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."eval_runs" x
      where coalesce(x."tenant_id"::text, '') = coalesce(page_eval_runs.tenant::text, '')
        and (
      not (
        v_filters -> 'datasetId' is not null
        and jsonb_typeof(v_filters -> 'datasetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'datasetId') = 'array'
          and jsonb_array_length(v_filters -> 'datasetId') = 0
        )
      )
      or x."dataset_id" = any((case
        when jsonb_typeof(v_filters -> 'datasetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'datasetId'))
        else array[v_filters ->> 'datasetId']
      end)::uuid[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'model' is not null
        and jsonb_typeof(v_filters -> 'model') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'model') = 'array'
          and jsonb_array_length(v_filters -> 'model') = 0
        )
      )
      or (x."model")::text = any((case
        when jsonb_typeof(v_filters -> 'model') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'model'))
        else array[v_filters ->> 'model']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'promptName' is not null
        and jsonb_typeof(v_filters -> 'promptName') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'promptName') = 'array'
          and jsonb_array_length(v_filters -> 'promptName') = 0
        )
      )
      or (x."prompt_name")::text = any((case
        when jsonb_typeof(v_filters -> 'promptName') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'promptName'))
        else array[v_filters ->> 'promptName']
      end)::text[])
    )
        and (v_search is null or x."prompt_name" ilike v_search or x."model" ilike v_search)
        and (v_after is null or (
          x."created_at" >= (v_after ->> 0)::timestamptz
          and (
            (x."created_at" > (v_after ->> 0)::timestamptz)
            or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by x."created_at" asc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'dataset_id', x."dataset_id", 'tenant_id', x."tenant_id", 'prompt_name', x."prompt_name", 'prompt_version', x."prompt_version", 'model', x."model", 'config', x."config", 'scorers', x."scorers", 'scorer_hash', x."scorer_hash", 'split', x."split", 'status', x."status", 'summary', x."summary", 'created_at', x."created_at", 'finished_at', x."finished_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."eval_runs" x
      where coalesce(x."tenant_id"::text, '') = coalesce(page_eval_runs.tenant::text, '')
        and (
      not (
        v_filters -> 'datasetId' is not null
        and jsonb_typeof(v_filters -> 'datasetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'datasetId') = 'array'
          and jsonb_array_length(v_filters -> 'datasetId') = 0
        )
      )
      or x."dataset_id" = any((case
        when jsonb_typeof(v_filters -> 'datasetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'datasetId'))
        else array[v_filters ->> 'datasetId']
      end)::uuid[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'model' is not null
        and jsonb_typeof(v_filters -> 'model') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'model') = 'array'
          and jsonb_array_length(v_filters -> 'model') = 0
        )
      )
      or (x."model")::text = any((case
        when jsonb_typeof(v_filters -> 'model') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'model'))
        else array[v_filters ->> 'model']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'promptName' is not null
        and jsonb_typeof(v_filters -> 'promptName') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'promptName') = 'array'
          and jsonb_array_length(v_filters -> 'promptName') = 0
        )
      )
      or (x."prompt_name")::text = any((case
        when jsonb_typeof(v_filters -> 'promptName') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'promptName'))
        else array[v_filters ->> 'promptName']
      end)::text[])
    )
        and (v_search is null or x."prompt_name" ilike v_search or x."model" ilike v_search)
        and (v_after is null or (x."created_at", x."id") < ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" desc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'finishedAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'dataset_id', x."dataset_id", 'tenant_id', x."tenant_id", 'prompt_name', x."prompt_name", 'prompt_version', x."prompt_version", 'model', x."model", 'config', x."config", 'scorers', x."scorers", 'scorer_hash', x."scorer_hash", 'split', x."split", 'status', x."status", 'summary', x."summary", 'created_at', x."created_at", 'finished_at', x."finished_at") as j, jsonb_build_array((coalesce(x."finished_at", 'epoch'::timestamptz))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."eval_runs" x
      where coalesce(x."tenant_id"::text, '') = coalesce(page_eval_runs.tenant::text, '')
        and (
      not (
        v_filters -> 'datasetId' is not null
        and jsonb_typeof(v_filters -> 'datasetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'datasetId') = 'array'
          and jsonb_array_length(v_filters -> 'datasetId') = 0
        )
      )
      or x."dataset_id" = any((case
        when jsonb_typeof(v_filters -> 'datasetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'datasetId'))
        else array[v_filters ->> 'datasetId']
      end)::uuid[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'model' is not null
        and jsonb_typeof(v_filters -> 'model') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'model') = 'array'
          and jsonb_array_length(v_filters -> 'model') = 0
        )
      )
      or (x."model")::text = any((case
        when jsonb_typeof(v_filters -> 'model') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'model'))
        else array[v_filters ->> 'model']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'promptName' is not null
        and jsonb_typeof(v_filters -> 'promptName') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'promptName') = 'array'
          and jsonb_array_length(v_filters -> 'promptName') = 0
        )
      )
      or (x."prompt_name")::text = any((case
        when jsonb_typeof(v_filters -> 'promptName') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'promptName'))
        else array[v_filters ->> 'promptName']
      end)::text[])
    )
        and (v_search is null or x."prompt_name" ilike v_search or x."model" ilike v_search)
        and (v_after is null or (
          coalesce(x."finished_at", 'epoch'::timestamptz) >= (v_after ->> 0)::timestamptz
          and (
            (coalesce(x."finished_at", 'epoch'::timestamptz) > (v_after ->> 0)::timestamptz)
            or (coalesce(x."finished_at", 'epoch'::timestamptz) = (v_after ->> 0)::timestamptz and x."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by coalesce(x."finished_at", 'epoch'::timestamptz) asc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'finishedAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'dataset_id', x."dataset_id", 'tenant_id', x."tenant_id", 'prompt_name', x."prompt_name", 'prompt_version', x."prompt_version", 'model', x."model", 'config', x."config", 'scorers', x."scorers", 'scorer_hash', x."scorer_hash", 'split', x."split", 'status', x."status", 'summary', x."summary", 'created_at', x."created_at", 'finished_at', x."finished_at") as j, jsonb_build_array((coalesce(x."finished_at", 'epoch'::timestamptz))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."eval_runs" x
      where coalesce(x."tenant_id"::text, '') = coalesce(page_eval_runs.tenant::text, '')
        and (
      not (
        v_filters -> 'datasetId' is not null
        and jsonb_typeof(v_filters -> 'datasetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'datasetId') = 'array'
          and jsonb_array_length(v_filters -> 'datasetId') = 0
        )
      )
      or x."dataset_id" = any((case
        when jsonb_typeof(v_filters -> 'datasetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'datasetId'))
        else array[v_filters ->> 'datasetId']
      end)::uuid[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'model' is not null
        and jsonb_typeof(v_filters -> 'model') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'model') = 'array'
          and jsonb_array_length(v_filters -> 'model') = 0
        )
      )
      or (x."model")::text = any((case
        when jsonb_typeof(v_filters -> 'model') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'model'))
        else array[v_filters ->> 'model']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'promptName' is not null
        and jsonb_typeof(v_filters -> 'promptName') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'promptName') = 'array'
          and jsonb_array_length(v_filters -> 'promptName') = 0
        )
      )
      or (x."prompt_name")::text = any((case
        when jsonb_typeof(v_filters -> 'promptName') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'promptName'))
        else array[v_filters ->> 'promptName']
      end)::text[])
    )
        and (v_search is null or x."prompt_name" ilike v_search or x."model" ilike v_search)
        and (v_after is null or (coalesce(x."finished_at", 'epoch'::timestamptz), x."id") < ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by coalesce(x."finished_at", 'epoch'::timestamptz) desc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."eval_runs" x
      where coalesce(x."tenant_id"::text, '') = coalesce(page_eval_runs.tenant::text, '')
        and (
      not (
        v_filters -> 'datasetId' is not null
        and jsonb_typeof(v_filters -> 'datasetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'datasetId') = 'array'
          and jsonb_array_length(v_filters -> 'datasetId') = 0
        )
      )
      or x."dataset_id" = any((case
        when jsonb_typeof(v_filters -> 'datasetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'datasetId'))
        else array[v_filters ->> 'datasetId']
      end)::uuid[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'model' is not null
        and jsonb_typeof(v_filters -> 'model') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'model') = 'array'
          and jsonb_array_length(v_filters -> 'model') = 0
        )
      )
      or (x."model")::text = any((case
        when jsonb_typeof(v_filters -> 'model') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'model'))
        else array[v_filters ->> 'model']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'promptName' is not null
        and jsonb_typeof(v_filters -> 'promptName') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'promptName') = 'array'
          and jsonb_array_length(v_filters -> 'promptName') = 0
        )
      )
      or (x."prompt_name")::text = any((case
        when jsonb_typeof(v_filters -> 'promptName') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'promptName'))
        else array[v_filters ->> 'promptName']
      end)::text[])
    )
        and (v_search is null or x."prompt_name" ilike v_search or x."model" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."page_eval_runs"(uuid, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."page_eval_runs"(uuid, jsonb) to service_role;

-- Adds items, each an object with input and optionally expected, metadata and
-- split (main or holdout). Returns the number added; a dataset holds at most 5000.
create or replace function "better_supabase"."create_eval_items"(dataset uuid, items jsonb)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_count integer;
begin
  if not exists (select 1 from "better_supabase"."eval_datasets" x where x."id" = create_eval_items.dataset) then
    raise exception 'No eval dataset %', create_eval_items.dataset using errcode = 'P0002', hint = 'AI_EVAL_DATASET_NOT_FOUND';
  end if;
  if jsonb_typeof(create_eval_items.items) is distinct from 'array' then
    raise exception 'items must be a JSON array' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  if exists (select 1 from jsonb_array_elements(create_eval_items.items) e where jsonb_typeof(e.value) <> 'object' or not (e.value ? 'input')) then
    raise exception 'every item needs an input' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  if exists (select 1 from jsonb_array_elements(create_eval_items.items) e where coalesce(e.value ->> 'split', 'main') not in ('main', 'holdout')) then
    raise exception 'split must be main or holdout' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  if (select count(*) from "better_supabase"."eval_items" x where x."dataset_id" = create_eval_items.dataset) + jsonb_array_length(create_eval_items.items) > 5000 then
    raise exception 'A dataset holds at most 5000 items' using errcode = '54000', hint = 'AI_EVAL_DATASET_FULL';
  end if;
  insert into "better_supabase"."eval_items" ("dataset_id", "input", "expected", "metadata", "split")
  select create_eval_items.dataset, e.value -> 'input', e.value -> 'expected', coalesce(e.value -> 'metadata', '{}'::jsonb), coalesce(e.value ->> 'split', 'main')
  from jsonb_array_elements(create_eval_items.items) e;
  get diagnostics v_count = row_count;
  return v_count;
end;
$$;
revoke execute on function "better_supabase"."create_eval_items"(uuid, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."create_eval_items"(uuid, jsonb) to service_role;

-- Copies rated ai-chat replies into a dataset: the user message before the
-- reply is the input, the rating, reason and comment go to the metadata, and a
-- thumbs up keeps the reply as the expected output. A reply that is already in
-- the dataset is skipped. A tenant's dataset only takes that tenant's chats.
create or replace function "better_supabase"."create_eval_items_from_feedback"(dataset uuid, rating integer default -1, since timestamptz default null, max_rows integer default 100)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_dataset "better_supabase"."eval_datasets"%rowtype;
  v_count integer;
begin
  select x.* into v_dataset from "better_supabase"."eval_datasets" x where x."id" = create_eval_items_from_feedback.dataset;
  if not found then
    raise exception 'No eval dataset %', create_eval_items_from_feedback.dataset using errcode = 'P0002', hint = 'AI_EVAL_DATASET_NOT_FOUND';
  end if;
  if create_eval_items_from_feedback.rating not in (-1, 1) then
    raise exception 'rating must be 1 or -1' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  with picked as materialized (
    select fb."chat_id" as chat_id, fb."message_id"::text as message_id,
      (select string_agg(p.value ->> 'text', '' order by p.ordinality) from jsonb_array_elements(case when jsonb_typeof(q.parts) = 'array' then q.parts else '[]'::jsonb end) with ordinality as p(value, ordinality) where p.value ->> 'type' = 'text') as prompt,
      (select string_agg(p.value ->> 'text', '' order by p.ordinality) from jsonb_array_elements(case when jsonb_typeof(a.parts) = 'array' then a.parts else '[]'::jsonb end) with ordinality as p(value, ordinality) where p.value ->> 'type' = 'text') as reply,
      fb."reason" as reason,
      fb."comment" as comment
    from "better_supabase"."ai_message_feedback" fb
    join "better_supabase"."ai_messages" a on a."chat_id" = fb."chat_id" and a."id" = fb."message_id"
    join "better_supabase"."ai_messages" q on q."chat_id" = a."chat_id" and q."id" = a."parent_id"
    join "better_supabase"."ai_chats" ch on ch."id" = fb."chat_id"
    where fb."rating" = create_eval_items_from_feedback.rating
      and (v_dataset."tenant_id" is null or ch."tenant_id" = v_dataset."tenant_id")
      and (create_eval_items_from_feedback.since is null or fb."updated_at" >= create_eval_items_from_feedback.since)
    order by fb."updated_at" desc
    limit least(greatest(coalesce(create_eval_items_from_feedback.max_rows, 100), 1), 1000)
  ), added as (
    insert into "better_supabase"."eval_items" ("dataset_id", "input", "expected", "metadata", "source_chat_id", "source_message_id")
    select v_dataset."id", jsonb_build_object('prompt', p.prompt),
      case when create_eval_items_from_feedback.rating = 1 then jsonb_build_object('output', p.reply) end,
      jsonb_build_object('source', 'ai-chat-feedback', 'rating', create_eval_items_from_feedback.rating, 'reason', p.reason, 'comment', p.comment, 'reply', p.reply),
      p.chat_id::text, p.message_id
    from picked p
    where p.prompt is not null
    on conflict do nothing
    returning 1
  )
  select count(*) into v_count from added;
  return v_count;
end;
$$;
revoke execute on function "better_supabase"."create_eval_items_from_feedback"(uuid, integer, timestamptz, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."create_eval_items_from_feedback"(uuid, integer, timestamptz, integer) to service_role;

-- The items of a dataset in id order after the given id. With pending_run,
-- only the items of that run's split that it has no result for yet, so a job
-- can resume.
create or replace function "better_supabase"."list_eval_items"(dataset uuid, pending_run uuid default null, after uuid default null, max_rows integer default 100)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', p."id", 'dataset_id', p."dataset_id", 'input', p."input", 'expected', p."expected", 'metadata', p."metadata", 'source_chat_id', p."source_chat_id", 'source_message_id', p."source_message_id", 'split', p."split", 'created_at', p."created_at") order by p."id"), '[]'::jsonb)
    from (
      select x.* from "better_supabase"."eval_items" x
      where x."dataset_id" = list_eval_items.dataset
        and (list_eval_items.after is null or x."id" > list_eval_items.after)
        and (list_eval_items.pending_run is null or (
          x."split" = (select y."split" from "better_supabase"."eval_runs" y where y."id" = list_eval_items.pending_run)
          and not exists (
            select 1 from "better_supabase"."eval_results" y where y."run_id" = list_eval_items.pending_run and y."item_id" = x."id"
          )
        ))
      order by x."id"
      limit least(greatest(coalesce(list_eval_items.max_rows, 100), 1), 1000)
    ) p
  );
end;
$$;
revoke execute on function "better_supabase"."list_eval_items"(uuid, uuid, uuid, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."list_eval_items"(uuid, uuid, uuid, integer) to service_role;

-- Starts a run of a dataset against one prompt version and model. config
-- holds what else decides the output (provider, temperature, topP,
-- maxOutputTokens, seed), so a compare can tell runs apart. scorers describes
-- the scorers the run uses and is kept with it, with a hash compare checks. An
-- llm_judge scorer needs a judgeModel other than the model under test, since a
-- model never grades itself. split is the part of the dataset the run covers.
-- calibration refuses an llm_judge scorer whose latest calibration is below its
-- minAgreementBps or has fewer labels than its minItems (20 without one).

create or replace function "better_supabase"."create_eval_run"(dataset uuid, prompt_name text, prompt_version integer, model text, scorers jsonb default '[]'::jsonb, config jsonb default '{}'::jsonb, split text default 'main', calibration jsonb default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_dataset "better_supabase"."eval_datasets"%rowtype;
  v_row "better_supabase"."eval_runs"%rowtype;
  v_scorers jsonb := coalesce(create_eval_run.scorers, '[]'::jsonb);
  v_config jsonb := coalesce(create_eval_run.config, '{}'::jsonb);
begin
  select x.* into v_dataset from "better_supabase"."eval_datasets" x where x."id" = create_eval_run.dataset;
  if not found then
    raise exception 'No eval dataset %', create_eval_run.dataset using errcode = 'P0002', hint = 'AI_EVAL_DATASET_NOT_FOUND';
  end if;
  if jsonb_typeof(v_scorers) <> 'array' or jsonb_typeof(v_config) <> 'object' then
    raise exception 'scorers must be a JSON array and config a JSON object' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  if exists (
    select 1 from jsonb_array_elements(v_scorers) e
    where e.value ->> 'kind' = 'llm_judge' and coalesce(e.value ->> 'judgeModel', '') = ''
  ) then
    raise exception 'An llm_judge scorer needs a judgeModel' using errcode = '22023', hint = 'AI_EVAL_JUDGE_INVALID';
  end if;
  if exists (
    select 1 from jsonb_array_elements(v_scorers) e
    where e.value ->> 'kind' = 'llm_judge' and e.value ->> 'judgeModel' = create_eval_run.model
  ) then
    raise exception 'The judge model % is the model under test', create_eval_run.model using errcode = '22023', hint = 'AI_EVAL_JUDGE_INVALID';
  end if;
  if coalesce(create_eval_run.split, 'main') not in ('main', 'holdout') then
    raise exception 'split must be main or holdout' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  if create_eval_run.calibration is not null then
    if jsonb_typeof(create_eval_run.calibration) <> 'object' or jsonb_typeof(create_eval_run.calibration -> 'minAgreementBps') is distinct from 'number' then
      raise exception 'calibration needs a minAgreementBps' using errcode = '22023', hint = 'AI_EVAL_INVALID';
    end if;
    if exists (
      select 1 from jsonb_array_elements(v_scorers) e
      where e.value ->> 'kind' = 'llm_judge' and not exists (
        select 1 from (
          select k."agreement_bps" as agreement, k."items" as labelled
          from "better_supabase"."eval_calibrations" k
          where k."scorer_hash" = encode(extensions.digest(e.value::text, 'sha256'), 'hex')
            and (k."tenant_id" is null or k."tenant_id" = v_dataset."tenant_id")
          order by k."created_at" desc limit 1
        ) latest
        where latest.agreement >= (create_eval_run.calibration ->> 'minAgreementBps')::numeric
          and latest.labelled >= coalesce((create_eval_run.calibration ->> 'minItems')::numeric, 20)
      )
    ) then
      raise exception 'An llm_judge scorer has no calibration that meets the requirement' using errcode = '22023', hint = 'AI_EVAL_JUDGE_UNCALIBRATED';
    end if;
  end if;
  insert into "better_supabase"."eval_runs" ("dataset_id", "tenant_id", "prompt_name", "prompt_version", "model", "config", "scorers", "scorer_hash", "split")
  values (create_eval_run.dataset, v_dataset."tenant_id", create_eval_run.prompt_name, create_eval_run.prompt_version, create_eval_run.model, v_config, v_scorers, encode(extensions.digest(v_scorers::text, 'sha256'), 'hex'), coalesce(create_eval_run.split, 'main'))
  returning * into v_row;
  return jsonb_build_object('id', v_row."id", 'dataset_id', v_row."dataset_id", 'tenant_id', v_row."tenant_id", 'prompt_name', v_row."prompt_name", 'prompt_version', v_row."prompt_version", 'model', v_row."model", 'config', v_row."config", 'scorers', v_row."scorers", 'scorer_hash', v_row."scorer_hash", 'split', v_row."split", 'status', v_row."status", 'summary', v_row."summary", 'created_at', v_row."created_at", 'finished_at', v_row."finished_at");
end;
$$;
revoke execute on function "better_supabase"."create_eval_run"(uuid, text, integer, text, jsonb, jsonb, text, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."create_eval_run"(uuid, text, integer, text, jsonb, jsonb, text, jsonb) to service_role;

-- Stores the output and scores of one item in a running run, replacing an
-- earlier result so a retried job is safe. scores maps a scorer name to
-- { score, passed, reason }; the result passes when there is no error and
-- every scorer passed.
create or replace function "better_supabase"."record_eval_result"(run uuid, item uuid, output text default null, scores jsonb default '{}'::jsonb, error text default null, latency_ms integer default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_run "better_supabase"."eval_runs"%rowtype;
  v_row "better_supabase"."eval_results"%rowtype;
  v_scores jsonb := coalesce(record_eval_result.scores, '{}'::jsonb);
begin
  select x.* into v_run from "better_supabase"."eval_runs" x where x."id" = record_eval_result.run;
  if not found then
    raise exception 'No eval run %', record_eval_result.run using errcode = 'P0002', hint = 'AI_EVAL_RUN_NOT_FOUND';
  end if;
  if v_run."status" <> 'running' then
    raise exception 'Eval run % is closed', record_eval_result.run using errcode = '55000', hint = 'AI_EVAL_RUN_CLOSED';
  end if;
  if not exists (select 1 from "better_supabase"."eval_items" x where x."id" = record_eval_result.item and x."dataset_id" = v_run."dataset_id") then
    raise exception 'No eval item %', record_eval_result.item using errcode = 'P0002', hint = 'AI_EVAL_ITEM_NOT_FOUND';
  end if;
  if jsonb_typeof(v_scores) <> 'object' then
    raise exception 'scores must be a JSON object' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  insert into "better_supabase"."eval_results" ("run_id", "item_id", "output", "scores", "passed", "error", "latency_ms")
  values (record_eval_result.run, record_eval_result.item, record_eval_result.output, v_scores,
    record_eval_result.error is null and not exists (select 1 from jsonb_each(v_scores) e where (e.value ->> 'passed') is distinct from 'true'),
    record_eval_result.error, record_eval_result.latency_ms)
  on conflict ("run_id", "item_id") do update set
    "output" = excluded."output", "scores" = excluded."scores", "passed" = excluded."passed",
    "error" = excluded."error", "latency_ms" = excluded."latency_ms", "created_at" = now()
  returning * into v_row;
  return jsonb_build_object('run_id', v_row."run_id", 'item_id', v_row."item_id", 'output', v_row."output", 'scores', v_row."scores", 'passed', v_row."passed", 'error', v_row."error", 'latency_ms', v_row."latency_ms", 'created_at', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."record_eval_result"(uuid, uuid, text, jsonb, text, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."record_eval_result"(uuid, uuid, text, jsonb, text, integer) to service_role;

-- The totals of a run: results, passed, failed, errored, the pass rate and the
-- average score and pass rate per scorer.
create or replace function "better_supabase"."eval_run_summary"(run uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'total', count(*),
    'passed', count(*) filter (where x."passed"),
    'failed', count(*) filter (where not x."passed" and x."error" is null),
    'errored', count(*) filter (where x."error" is not null),
    'passRate', coalesce(round(avg(case when x."passed" then 1 else 0 end), 4), 0),
    'scorers', coalesce((
      select jsonb_object_agg(t.name, jsonb_build_object('avg', t.mean, 'passRate', t.rate))
      from (
        select e.key as name, round(avg((e.value ->> 'score')::numeric), 4) as mean,
          round(avg(case when (e.value ->> 'passed') = 'true' then 1 else 0 end), 4) as rate
        from "better_supabase"."eval_results" y, jsonb_each(y."scores") e
        where y."run_id" = eval_run_summary.run
        group by e.key
      ) t
    ), '{}'::jsonb)
  )
  from "better_supabase"."eval_results" x where x."run_id" = eval_run_summary.run;
$$;
revoke execute on function "better_supabase"."eval_run_summary"(uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."eval_run_summary"(uuid) to service_role;

-- Closes a running run (completed, failed or cancelled) and stores its summary.
create or replace function "better_supabase"."finish_eval_run"(run uuid, status text default 'completed')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."eval_runs"%rowtype;
begin
  if finish_eval_run.status not in ('completed', 'failed', 'cancelled') then
    raise exception 'status must be completed, failed or cancelled' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  update "better_supabase"."eval_runs" x set "status" = finish_eval_run.status, "summary" = "better_supabase"."eval_run_summary"(finish_eval_run.run), "finished_at" = now()
  where x."id" = finish_eval_run.run and x."status" = 'running'
  returning * into v_row;
  if not found then
    select x.* into v_row from "better_supabase"."eval_runs" x where x."id" = finish_eval_run.run;
    if not found then
      raise exception 'No eval run %', finish_eval_run.run using errcode = 'P0002', hint = 'AI_EVAL_RUN_NOT_FOUND';
    end if;
  end if;
  return jsonb_build_object('id', v_row."id", 'dataset_id', v_row."dataset_id", 'tenant_id', v_row."tenant_id", 'prompt_name', v_row."prompt_name", 'prompt_version', v_row."prompt_version", 'model', v_row."model", 'config', v_row."config", 'scorers', v_row."scorers", 'scorer_hash', v_row."scorer_hash", 'split', v_row."split", 'status', v_row."status", 'summary', v_row."summary", 'created_at', v_row."created_at", 'finished_at', v_row."finished_at");
end;
$$;
revoke execute on function "better_supabase"."finish_eval_run"(uuid, text) from public, anon, authenticated;
grant execute on function "better_supabase"."finish_eval_run"(uuid, text) to service_role;

create or replace function "better_supabase"."get_eval_run"(run uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."eval_runs"%rowtype;
begin
  select x.* into v_row from "better_supabase"."eval_runs" x where x."id" = get_eval_run.run;
  if not found then
    return null;
  end if;
  return jsonb_build_object('id', v_row."id", 'dataset_id', v_row."dataset_id", 'tenant_id', v_row."tenant_id", 'prompt_name', v_row."prompt_name", 'prompt_version', v_row."prompt_version", 'model', v_row."model", 'config', v_row."config", 'scorers', v_row."scorers", 'scorer_hash', v_row."scorer_hash", 'split', v_row."split", 'status', v_row."status", 'summary', v_row."summary", 'created_at', v_row."created_at", 'finished_at', v_row."finished_at");
end;
$$;
revoke execute on function "better_supabase"."get_eval_run"(uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."get_eval_run"(uuid) to service_role;

-- The runs of a dataset, newest first.
create or replace function "better_supabase"."list_eval_runs"(dataset uuid, max_rows integer default 50)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', p."id", 'dataset_id', p."dataset_id", 'tenant_id', p."tenant_id", 'prompt_name', p."prompt_name", 'prompt_version', p."prompt_version", 'model', p."model", 'config', p."config", 'scorers', p."scorers", 'scorer_hash', p."scorer_hash", 'split', p."split", 'status', p."status", 'summary', p."summary", 'created_at', p."created_at", 'finished_at', p."finished_at") order by p."created_at" desc), '[]'::jsonb)
    from (
      select x.* from "better_supabase"."eval_runs" x where x."dataset_id" = list_eval_runs.dataset
      order by x."created_at" desc limit least(greatest(coalesce(list_eval_runs.max_rows, 100), 1), 1000)
    ) p
  );
end;
$$;
revoke execute on function "better_supabase"."list_eval_runs"(uuid, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."list_eval_runs"(uuid, integer) to service_role;

-- The results of a run in item order after the given item, optionally only
-- the ones that did not pass.
create or replace function "better_supabase"."list_eval_results"(run uuid, only_failed boolean default false, after uuid default null, max_rows integer default 100)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  return (
    select coalesce(jsonb_agg(jsonb_build_object('run_id', p."run_id", 'item_id', p."item_id", 'output', p."output", 'scores', p."scores", 'passed', p."passed", 'error', p."error", 'latency_ms', p."latency_ms", 'created_at', p."created_at") order by p."item_id"), '[]'::jsonb)
    from (
      select x.* from "better_supabase"."eval_results" x
      where x."run_id" = list_eval_results.run
        and (not coalesce(list_eval_results.only_failed, false) or not x."passed")
        and (list_eval_results.after is null or x."item_id" > list_eval_results.after)
      order by x."item_id" limit least(greatest(coalesce(list_eval_results.max_rows, 100), 1), 1000)
    ) p
  );
end;
$$;
revoke execute on function "better_supabase"."list_eval_results"(uuid, boolean, uuid, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."list_eval_results"(uuid, boolean, uuid, integer) to service_role;

-- Compares two runs of the same dataset. An item regressed when the base run
-- passed it and the candidate did not, or, with score_drop, when its average
-- score fell by more than that. It improved on the reverse. Items only one run
-- has a result for count as missing. Runs compare only under the same sampling
-- (temperature, topP, maxOutputTokens, seed), split and scorers: a
-- difference is refused unless allow_mismatch is true, and mismatches names
-- each one either way. The model and provider may differ, since that is what
-- a compare usually tests.

create or replace function "better_supabase"."compare_eval_runs"(base uuid, candidate uuid, score_drop numeric default null, allow_mismatch boolean default false)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_base "better_supabase"."eval_runs"%rowtype;
  v_candidate "better_supabase"."eval_runs"%rowtype;
  v_base_summary jsonb;
  v_candidate_summary jsonb;
  v_mismatches jsonb;
begin
  select x.* into v_base from "better_supabase"."eval_runs" x where x."id" = compare_eval_runs.base;
  if not found then
    raise exception 'No eval run %', compare_eval_runs.base using errcode = 'P0002', hint = 'AI_EVAL_RUN_NOT_FOUND';
  end if;
  select x.* into v_candidate from "better_supabase"."eval_runs" x where x."id" = compare_eval_runs.candidate;
  if not found then
    raise exception 'No eval run %', compare_eval_runs.candidate using errcode = 'P0002', hint = 'AI_EVAL_RUN_NOT_FOUND';
  end if;
  if v_base."dataset_id" <> v_candidate."dataset_id" then
    raise exception 'Runs belong to different datasets' using errcode = '22023', hint = 'AI_EVAL_RUN_MISMATCH';
  end if;
  select coalesce(jsonb_agg(k.key order by k.key), '[]'::jsonb) into v_mismatches
  from (
    select c.key from unnest(array['temperature', 'topP', 'maxOutputTokens', 'seed']) as c(key)
    where v_base."config" -> c.key is distinct from v_candidate."config" -> c.key
    union all
    select 'split' where v_base."split" <> v_candidate."split"
    union all
    select 'scorers'
    where coalesce(v_base."scorer_hash", encode(extensions.digest(v_base."scorers"::text, 'sha256'), 'hex'))
      is distinct from coalesce(v_candidate."scorer_hash", encode(extensions.digest(v_candidate."scorers"::text, 'sha256'), 'hex'))
  ) k;
  if jsonb_array_length(v_mismatches) > 0 and not coalesce(compare_eval_runs.allow_mismatch, false) then
    raise exception 'The runs differ in %; pass allow_mismatch to compare them anyway', v_mismatches::text using errcode = '22023', hint = 'AI_EVAL_RUN_MISMATCH';
  end if;
  v_base_summary := "better_supabase"."eval_run_summary"(compare_eval_runs.base);
  v_candidate_summary := "better_supabase"."eval_run_summary"(compare_eval_runs.candidate);
  return (
    with joined as materialized (
      select coalesce(b."item_id", c."item_id") as item,
        b."passed" as base_passed, c."passed" as candidate_passed,
        (select avg((e.value ->> 'score')::numeric) from jsonb_each(b."scores") e) as base_score, (select avg((e.value ->> 'score')::numeric) from jsonb_each(c."scores") e) as candidate_score,
        b."output" as base_output, c."output" as candidate_output
      from (select * from "better_supabase"."eval_results" where "run_id" = compare_eval_runs.base) b
      full join (select * from "better_supabase"."eval_results" where "run_id" = compare_eval_runs.candidate) c on c."item_id" = b."item_id"
    ), tagged as (
      select j.*, case
        when j.base_passed is null or j.candidate_passed is null then 'missing'
        when j.base_passed and not j.candidate_passed then 'regression'
        when not j.base_passed and j.candidate_passed then 'improvement'
        when compare_eval_runs.score_drop is not null and j.base_score - j.candidate_score > compare_eval_runs.score_drop then 'regression'
        when compare_eval_runs.score_drop is not null and j.candidate_score - j.base_score > compare_eval_runs.score_drop then 'improvement'
        else 'unchanged' end as kind
      from joined j
    )
    select jsonb_build_object(
      'base', v_base_summary,
      'candidate', v_candidate_summary,
      'mismatches', v_mismatches,
      'pass_rate_delta', round(coalesce((v_candidate_summary ->> 'passRate')::numeric, 0) - coalesce((v_base_summary ->> 'passRate')::numeric, 0), 4),
      'regressions', coalesce(jsonb_agg(jsonb_build_object('item_id', t.item, 'base_score', t.base_score, 'candidate_score', t.candidate_score, 'base_output', t.base_output, 'candidate_output', t.candidate_output) order by t.item) filter (where t.kind = 'regression'), '[]'::jsonb),
      'improvements', coalesce(jsonb_agg(jsonb_build_object('item_id', t.item, 'base_score', t.base_score, 'candidate_score', t.candidate_score) order by t.item) filter (where t.kind = 'improvement'), '[]'::jsonb),
      'unchanged', count(*) filter (where t.kind = 'unchanged'),
      'missing', count(*) filter (where t.kind = 'missing')
    )
    from tagged t
  );
end;
$$;
revoke execute on function "better_supabase"."compare_eval_runs"(uuid, uuid, numeric, boolean) from public, anon, authenticated;
grant execute on function "better_supabase"."compare_eval_runs"(uuid, uuid, numeric, boolean) to service_role;

-- How well a scorer agrees with people, one row per check. scorer_hash is the
-- hash of the whole scorer description, so a changed rubric, threshold or judge
-- model starts without one.
create table "better_supabase"."eval_calibrations" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid,
  "scorer" jsonb not null constraint bsb_eval_calibrations_scorer_check check (jsonb_typeof("scorer") = 'object'),
  "scorer_hash" text not null,
  "items" integer not null constraint bsb_eval_calibrations_items_check check ("items" >= 1),
  "agreed" integer not null constraint bsb_eval_calibrations_check check ("agreed" >= 0 and "agreed" <= "items"),
  "false_passes" integer not null constraint bsb_eval_calibrations_false_passes_check check ("false_passes" >= 0),
  "false_fails" integer not null constraint bsb_eval_calibrations_false_fails_check check ("false_fails" >= 0),
  "agreement_bps" integer not null constraint bsb_eval_calibrations_agreement_bps_check check ("agreement_bps" >= 0 and "agreement_bps" <= 10000),
  "created_at" timestamptz not null default now()
);
create index "eval_calibrations_scorer_idx" on "better_supabase"."eval_calibrations" ("tenant_id", "scorer_hash", "created_at" desc);
alter table "better_supabase"."eval_calibrations" enable row level security;
revoke all on "better_supabase"."eval_calibrations" from public, anon, authenticated;
grant all on "better_supabase"."eval_calibrations" to service_role;

-- A monitor scores sample_bps of the finished ai-chat runs. It keeps no prompt
-- and no answer: the run holds those, under that chat's own access and
-- retention.
create table "better_supabase"."eval_monitors" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid,
  "name" text not null constraint bsb_eval_monitors_name_check check ("name" ~ '^[a-z0-9][a-z0-9_.:/-]{0,127}$'),
  "agent_id" text,
  "sample_bps" integer not null constraint bsb_eval_monitors_sample_bps_check check ("sample_bps" >= 1 and "sample_bps" <= 10000),
  "scorers" jsonb not null constraint bsb_eval_monitors_scorers_check check (jsonb_typeof("scorers") = 'array'),
  "alert_below_bps" integer constraint bsb_eval_monitors_alert_below_bps_check check ("alert_below_bps" >= 1 and "alert_below_bps" <= 10000),
  "window_size" integer not null default 100 constraint bsb_eval_monitors_window_size_check check ("window_size" >= 20 and "window_size" <= 1000),
  "enabled" boolean not null default true,
  "notified_status" text not null default 'ok' constraint bsb_eval_monitors_notified_status_check check ("notified_status" in ('ok', 'failing')),
  "created_at" timestamptz not null default now()
);
create unique index "bsb_eval_monitors_key" on "better_supabase"."eval_monitors" ((coalesce("tenant_id"::text, '')), "name");
create index "eval_monitors_tenant_idx" on "better_supabase"."eval_monitors" ("tenant_id");
alter table "better_supabase"."eval_monitors" enable row level security;
revoke all on "better_supabase"."eval_monitors" from public, anon, authenticated;
grant all on "better_supabase"."eval_monitors" to service_role;

create table "better_supabase"."eval_monitor_scores" (
  "monitor_id" uuid not null references "better_supabase"."eval_monitors" ("id") on delete cascade,
  "run_id" uuid not null,
  "scores" jsonb not null default '{}'::jsonb constraint bsb_eval_monitor_scores_scores_check check (jsonb_typeof("scores") = 'object'),
  "passed" boolean not null,
  "error" text,
  "created_at" timestamptz not null default now(),
  primary key ("monitor_id", "run_id")
);
create index "eval_monitor_scores_recent_idx" on "better_supabase"."eval_monitor_scores" ("monitor_id", "created_at" desc);
alter table "better_supabase"."eval_monitor_scores" enable row level security;
revoke all on "better_supabase"."eval_monitor_scores" from public, anon, authenticated;
grant all on "better_supabase"."eval_monitor_scores" to service_role;

-- Stores how a scorer did against human labels. labels is an array of objects
-- with expected (the person's verdict) and actual (the scorer's).
create or replace function "better_supabase"."record_eval_calibration"(scorer jsonb, labels jsonb, tenant uuid default null)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."eval_calibrations"%rowtype;
  v_items integer;
  v_false_passes integer;
  v_false_fails integer;
begin
  if jsonb_typeof(record_eval_calibration.scorer) is distinct from 'object' or jsonb_typeof(record_eval_calibration.labels) is distinct from 'array' then
    raise exception 'scorer must be a JSON object and labels a JSON array' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  if exists (
    select 1 from jsonb_array_elements(record_eval_calibration.labels) e
    where jsonb_typeof(e.value -> 'expected') is distinct from 'boolean' or jsonb_typeof(e.value -> 'actual') is distinct from 'boolean'
  ) or jsonb_array_length(record_eval_calibration.labels) = 0 then
    raise exception 'every label needs an expected and an actual verdict' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  select count(*),
    count(*) filter (where e.value -> 'actual' = 'true'::jsonb and e.value -> 'expected' = 'false'::jsonb),
    count(*) filter (where e.value -> 'actual' = 'false'::jsonb and e.value -> 'expected' = 'true'::jsonb)
  into v_items, v_false_passes, v_false_fails
  from jsonb_array_elements(record_eval_calibration.labels) e;
  insert into "better_supabase"."eval_calibrations" ("tenant_id", "scorer", "scorer_hash", "items", "agreed", "false_passes", "false_fails", "agreement_bps")
  values (record_eval_calibration.tenant, record_eval_calibration.scorer, encode(extensions.digest(record_eval_calibration.scorer::text, 'sha256'), 'hex'),
    v_items, v_items - v_false_passes - v_false_fails, v_false_passes, v_false_fails,
    floor((v_items - v_false_passes - v_false_fails) * 10000.0 / v_items)::integer)
  returning * into v_row;
  return jsonb_build_object('id', v_row."id", 'tenant_id', v_row."tenant_id", 'scorer', v_row."scorer", 'scorer_hash', v_row."scorer_hash", 'items', v_row."items", 'agreed', v_row."agreed", 'false_passes', v_row."false_passes", 'false_fails', v_row."false_fails", 'agreement_bps', v_row."agreement_bps", 'created_at', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."record_eval_calibration"(jsonb, jsonb, uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."record_eval_calibration"(jsonb, jsonb, uuid) to service_role;

-- The latest calibration of exactly this scorer that a tenant may use: its own
-- or the system's. Null when there is none.
create or replace function "better_supabase"."get_eval_calibration"(scorer jsonb, tenant uuid default null)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."eval_calibrations"%rowtype;
begin
  select x.* into v_row from "better_supabase"."eval_calibrations" x
  where x."scorer_hash" = encode(extensions.digest(get_eval_calibration.scorer::text, 'sha256'), 'hex')
    and (x."tenant_id" is null or x."tenant_id" = get_eval_calibration.tenant)
  order by x."created_at" desc limit 1;
  if not found then
    return null;
  end if;
  return jsonb_build_object('id', v_row."id", 'tenant_id', v_row."tenant_id", 'scorer', v_row."scorer", 'scorer_hash', v_row."scorer_hash", 'items', v_row."items", 'agreed', v_row."agreed", 'false_passes', v_row."false_passes", 'false_fails', v_row."false_fails", 'agreement_bps', v_row."agreement_bps", 'created_at', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."get_eval_calibration"(jsonb, uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."get_eval_calibration"(jsonb, uuid) to service_role;

-- Creates a monitor for a tenant's runs (every tenant's without one), or
-- changes the one with that name. A new threshold or scorer keeps its scores.
create or replace function "better_supabase"."upsert_eval_monitor"(name text, sample_bps integer, scorers jsonb, tenant uuid default null, agent text default null, alert_below_bps integer default null, window_size integer default 100, enabled boolean default true, calibration jsonb default null)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."eval_monitors"%rowtype;
begin
  if jsonb_typeof(upsert_eval_monitor.scorers) is distinct from 'array' or jsonb_array_length(upsert_eval_monitor.scorers) = 0 then
    raise exception 'scorers must be a JSON array with a scorer' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  if exists (
    select 1 from jsonb_array_elements(upsert_eval_monitor.scorers) e
    where e.value ->> 'kind' = 'llm_judge' and coalesce(e.value ->> 'judgeModel', '') = ''
  ) then
    raise exception 'An llm_judge scorer needs a judgeModel' using errcode = '22023', hint = 'AI_EVAL_JUDGE_INVALID';
  end if;
  if upsert_eval_monitor.calibration is not null then
    if jsonb_typeof(upsert_eval_monitor.calibration) <> 'object' or jsonb_typeof(upsert_eval_monitor.calibration -> 'minAgreementBps') is distinct from 'number' then
      raise exception 'calibration needs a minAgreementBps' using errcode = '22023', hint = 'AI_EVAL_INVALID';
    end if;
    if exists (
      select 1 from jsonb_array_elements(upsert_eval_monitor.scorers) e
      where e.value ->> 'kind' = 'llm_judge' and not exists (
        select 1 from (
          select k."agreement_bps" as agreement, k."items" as labelled
          from "better_supabase"."eval_calibrations" k
          where k."scorer_hash" = encode(extensions.digest(e.value::text, 'sha256'), 'hex')
            and (k."tenant_id" is null or k."tenant_id" = upsert_eval_monitor.tenant)
          order by k."created_at" desc limit 1
        ) latest
        where latest.agreement >= (upsert_eval_monitor.calibration ->> 'minAgreementBps')::numeric
          and latest.labelled >= coalesce((upsert_eval_monitor.calibration ->> 'minItems')::numeric, 20)
      )
    ) then
      raise exception 'An llm_judge scorer has no calibration that meets the requirement' using errcode = '22023', hint = 'AI_EVAL_JUDGE_UNCALIBRATED';
    end if;
  end if;
  insert into "better_supabase"."eval_monitors" ("tenant_id", "name", "agent_id", "sample_bps", "scorers", "alert_below_bps", "window_size", "enabled")
  values (upsert_eval_monitor.tenant, upsert_eval_monitor.name, upsert_eval_monitor.agent, upsert_eval_monitor.sample_bps, upsert_eval_monitor.scorers, upsert_eval_monitor.alert_below_bps, coalesce(upsert_eval_monitor.window_size, 100), coalesce(upsert_eval_monitor.enabled, true))
  on conflict ((coalesce("tenant_id"::text, '')), "name") do update set
    "agent_id" = excluded."agent_id", "sample_bps" = excluded."sample_bps", "scorers" = excluded."scorers",
    "alert_below_bps" = excluded."alert_below_bps", "window_size" = excluded."window_size", "enabled" = excluded."enabled"
  returning * into v_row;
  return jsonb_build_object('id', v_row."id", 'tenant_id', v_row."tenant_id", 'name', v_row."name", 'agent_id', v_row."agent_id", 'sample_bps', v_row."sample_bps", 'scorers', v_row."scorers", 'alert_below_bps', v_row."alert_below_bps", 'window_size', v_row."window_size", 'enabled', v_row."enabled", 'notified_status', v_row."notified_status", 'created_at', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."upsert_eval_monitor"(text, integer, jsonb, uuid, text, integer, integer, boolean, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."upsert_eval_monitor"(text, integer, jsonb, uuid, text, integer, integer, boolean, jsonb) to service_role;

create or replace function "better_supabase"."get_eval_monitor"(monitor uuid)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."eval_monitors"%rowtype;
begin
  select x.* into v_row from "better_supabase"."eval_monitors" x where x."id" = get_eval_monitor.monitor;
  if not found then
    return null;
  end if;
  return jsonb_build_object('id', v_row."id", 'tenant_id', v_row."tenant_id", 'name', v_row."name", 'agent_id', v_row."agent_id", 'sample_bps', v_row."sample_bps", 'scorers', v_row."scorers", 'alert_below_bps', v_row."alert_below_bps", 'window_size', v_row."window_size", 'enabled', v_row."enabled", 'notified_status', v_row."notified_status", 'created_at', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."get_eval_monitor"(uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."get_eval_monitor"(uuid) to service_role;

-- A tenant's monitors (the system's without one), by name.
create or replace function "better_supabase"."list_eval_monitors"(tenant uuid default null, max_rows integer default 200)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_column
begin
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', p."id", 'tenant_id', p."tenant_id", 'name', p."name", 'agent_id', p."agent_id", 'sample_bps', p."sample_bps", 'scorers', p."scorers", 'alert_below_bps', p."alert_below_bps", 'window_size', p."window_size", 'enabled', p."enabled", 'notified_status', p."notified_status", 'created_at', p."created_at") order by p."name", p."id"), '[]'::jsonb)
    from (
      select x.* from "better_supabase"."eval_monitors" x
      where coalesce(x."tenant_id"::text, '') = coalesce(list_eval_monitors.tenant::text, '')
      order by x."name", x."id"
      limit least(greatest(coalesce(list_eval_monitors.max_rows, 200), 1), 1000)
    ) p
  );
end;
$$;
revoke execute on function "better_supabase"."list_eval_monitors"(uuid, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."list_eval_monitors"(uuid, integer) to service_role;

-- The completed ai-chat runs an enabled monitor still has to score, oldest
-- first, with the question and the answer. Which runs are in the sample depends
-- on the monitor and the run alone, so a retry picks the same ones. Runs from
-- before the monitor, or that ended over 7 days ago, are left out, and so are
-- those of temporary chats, which are not kept.
create or replace function "better_supabase"."list_eval_monitor_samples"(monitor uuid, max_rows integer default 50)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_monitor "better_supabase"."eval_monitors"%rowtype;
begin
  select x.* into v_monitor from "better_supabase"."eval_monitors" x where x."id" = list_eval_monitor_samples.monitor;
  if not found then
    raise exception 'No eval monitor %', list_eval_monitor_samples.monitor using errcode = 'P0002', hint = 'AI_EVAL_MONITOR_NOT_FOUND';
  end if;
  if not v_monitor."enabled" then
    return '[]'::jsonb;
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object(
      'run_id', p.id, 'model', p.model, 'response_id', p.response_id, 'ended_at', p.ended_at, 'input', p.input, 'output', p.output
    ) order by p.ended_at, p.id), '[]'::jsonb)
    from (
      select x."id" as id, x."model" as model, x."provider_generation_id" as response_id, x."ended_at" as ended_at,
        (select string_agg(p.value ->> 'text', '' order by p.ordinality) from jsonb_array_elements(case when jsonb_typeof(q."parts") = 'array' then q."parts" else '[]'::jsonb end) with ordinality as p(value, ordinality) where p.value ->> 'type' = 'text') as input, (select string_agg(p.value ->> 'text', '' order by p.ordinality) from jsonb_array_elements(case when jsonb_typeof(a."parts") = 'array' then a."parts" else '[]'::jsonb end) with ordinality as p(value, ordinality) where p.value ->> 'type' = 'text') as output
      from "better_supabase"."ai_runs" x
      join "better_supabase"."ai_chats" c on c."id" = x."chat_id" and not c."is_temporary"
      join "better_supabase"."ai_messages" a on a."chat_id" = x."chat_id" and a."id" = x."assistant_message_id"
      join "better_supabase"."ai_messages" q on q."chat_id" = a."chat_id" and q."id" = a."parent_id"
      where x."status" = 'completed'
        and x."started_at" >= v_monitor."created_at" and x."ended_at" >= now() - interval '7 days'
        and (v_monitor."tenant_id" is null or x."tenant_id" = v_monitor."tenant_id")
        and (v_monitor."agent_id" is null or x."agent_id"::text = v_monitor."agent_id")
        and ('x' || substr(md5(v_monitor."id"::text || ':' || x."id"::text), 1, 7))::bit(28)::integer % 10000 < v_monitor."sample_bps"
        and (select string_agg(p.value ->> 'text', '' order by p.ordinality) from jsonb_array_elements(case when jsonb_typeof(a."parts") = 'array' then a."parts" else '[]'::jsonb end) with ordinality as p(value, ordinality) where p.value ->> 'type' = 'text') is not null
        and not exists (select 1 from "better_supabase"."eval_monitor_scores" y where y."monitor_id" = v_monitor."id" and y."run_id" = x."id")
      order by x."ended_at", x."id"
      limit least(greatest(coalesce(list_eval_monitor_samples.max_rows, 50), 1), 500)
    ) p
  );
end;
$$;
revoke execute on function "better_supabase"."list_eval_monitor_samples"(uuid, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."list_eval_monitor_samples"(uuid, integer) to service_role;

-- Stores the scores of one run. A retry replaces them. The run passes when
-- there is no error and every scorer passed.
create or replace function "better_supabase"."record_eval_monitor_score"(monitor uuid, run uuid, scores jsonb default '{}'::jsonb, error text default null)
returns void
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_scores jsonb := coalesce(record_eval_monitor_score.scores, '{}'::jsonb);
begin
  if not exists (select 1 from "better_supabase"."eval_monitors" x where x."id" = record_eval_monitor_score.monitor) then
    raise exception 'No eval monitor %', record_eval_monitor_score.monitor using errcode = 'P0002', hint = 'AI_EVAL_MONITOR_NOT_FOUND';
  end if;
  if jsonb_typeof(v_scores) <> 'object' then
    raise exception 'scores must be a JSON object' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  insert into "better_supabase"."eval_monitor_scores" ("monitor_id", "run_id", "scores", "passed", "error")
  values (record_eval_monitor_score.monitor, record_eval_monitor_score.run, v_scores,
    record_eval_monitor_score.error is null and not exists (select 1 from jsonb_each(v_scores) e where (e.value ->> 'passed') is distinct from 'true'),
    record_eval_monitor_score.error)
  on conflict ("monitor_id", "run_id") do update set
    "scores" = excluded."scores", "passed" = excluded."passed", "error" = excluded."error";
end;
$$;
revoke execute on function "better_supabase"."record_eval_monitor_score"(uuid, uuid, jsonb, text) from public, anon, authenticated;
grant execute on function "better_supabase"."record_eval_monitor_score"(uuid, uuid, jsonb, text) to service_role;

-- The pass rate over a monitor's latest window_size scored runs. A run whose
-- scoring failed counts as errored and not toward the rate. status is pending
-- below 20 scores, failing under alert_below_bps and ok otherwise.
create or replace function "better_supabase"."get_eval_monitor_health"(monitor uuid)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_monitor "better_supabase"."eval_monitors"%rowtype;
  v_scored integer;
  v_passed integer;
  v_errored integer;
  v_rate integer;
begin
  select x.* into v_monitor from "better_supabase"."eval_monitors" x where x."id" = get_eval_monitor_health.monitor;
  if not found then
    raise exception 'No eval monitor %', get_eval_monitor_health.monitor using errcode = 'P0002', hint = 'AI_EVAL_MONITOR_NOT_FOUND';
  end if;
  select count(*) filter (where w."error" is null), count(*) filter (where w."passed"), count(*) filter (where w."error" is not null)
  into v_scored, v_passed, v_errored
  from (
    select x.* from "better_supabase"."eval_monitor_scores" x where x."monitor_id" = v_monitor."id"
    order by x."created_at" desc limit v_monitor."window_size"
  ) w;
  v_rate := case when v_scored > 0 then floor(v_passed * 10000.0 / v_scored)::integer end;
  return jsonb_build_object(
    'scored', v_scored,
    'passed', v_passed,
    'errored', v_errored,
    'pass_rate_bps', v_rate,
    'status', case
      when v_scored < 20 then 'pending'
      when v_monitor."alert_below_bps" is not null and v_rate < v_monitor."alert_below_bps" then 'failing'
      else 'ok' end,
    'notified_status', v_monitor."notified_status"
  );
end;
$$;
revoke execute on function "better_supabase"."get_eval_monitor_health"(uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."get_eval_monitor_health"(uuid) to service_role;

-- Records that people were told about a monitor's status, so a job that was
-- stopped before it could tell them tries again.
create or replace function "better_supabase"."acknowledge_eval_monitor_status"(monitor uuid, status text)
returns void
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
begin
  if acknowledge_eval_monitor_status.status not in ('ok', 'failing') then
    raise exception 'status must be ok or failing' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  update "better_supabase"."eval_monitors" x set "notified_status" = acknowledge_eval_monitor_status.status
  where x."id" = acknowledge_eval_monitor_status.monitor;
  if not found then
    raise exception 'No eval monitor %', acknowledge_eval_monitor_status.monitor using errcode = 'P0002', hint = 'AI_EVAL_MONITOR_NOT_FOUND';
  end if;
end;
$$;
revoke execute on function "better_supabase"."acknowledge_eval_monitor_status"(uuid, text) from public, anon, authenticated;
grant execute on function "better_supabase"."acknowledge_eval_monitor_status"(uuid, text) to service_role;

-- ==== with every module: data supabase/better-supabase-data/900_better_supabase_182_ai_evals.sql
-- better-supabase module: ai-evals
-- @bsb-block-data ai-evals
-- @bsb-hash sha256:897a6593f7fe28e47e0970dc6530a04a5c0600f6d6d4131e3fcad3d00556f8be
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('ai-evals', 3, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== schema app_private: schema supabase/schemas/900_better_supabase_182_ai_evals.sql
-- better-supabase module: ai-evals
-- @bsb-block ai-evals@3 managed
-- @bsb-hash sha256:1315edf54e690694a219570f5192555d198d2135156e4990dc24f4ba154e2f3c
-- Evaluation datasets of inputs and expected outputs (imported or taken from rated ai-chat replies), runs against a prompt version and model, a score per scorer and item, and a regression compare between two runs. A judge is calibrated against human labels, and a monitor scores a sample of finished ai-chat runs. Only the service role reads and writes them.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

create schema if not exists "app_private";
grant usage on schema "app_private" to anon, authenticated, service_role;
alter default privileges for role postgres in schema "app_private" revoke all on tables from public, anon, authenticated;
alter default privileges for role postgres in schema "app_private" revoke all on sequences from public, anon, authenticated;
alter default privileges for role postgres in schema "app_private" revoke all on functions from public, anon, authenticated;
-- Evaluation datasets and runs. A dataset holds items (an input and, when
-- known, the expected output); a run replays the items against one prompt
-- version and model and keeps a score per scorer for each item. Inputs and
-- outputs can hold user content, so only the service role reads and writes
-- them.
create table "app_private"."eval_datasets" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid,
  "name" text not null constraint bsb_eval_datasets_name_check check ("name" ~ '^[a-z0-9][a-z0-9_.:/-]{0,127}$'),
  "description" text constraint bsb_eval_datasets_description_check check (length("description") <= 2000),
  "created_at" timestamptz not null default now()
);
create unique index "bsb_eval_datasets_key" on "app_private"."eval_datasets" ((coalesce("tenant_id"::text, '')), "name");
alter table "app_private"."eval_datasets" enable row level security;
revoke all on "app_private"."eval_datasets" from public, anon, authenticated;
grant all on "app_private"."eval_datasets" to service_role;

create table "app_private"."eval_items" (
  "id" uuid primary key default gen_random_uuid(),
  "dataset_id" uuid not null references "app_private"."eval_datasets" ("id") on delete cascade,
  "input" jsonb not null,
  "expected" jsonb,
  "metadata" jsonb not null default '{}'::jsonb constraint bsb_eval_items_metadata_check check (jsonb_typeof("metadata") = 'object'),
  "source_chat_id" text,
  "source_message_id" text,
  "split" text not null default 'main' constraint bsb_eval_items_split_check check ("split" in ('main', 'holdout')),
  "created_at" timestamptz not null default now()
);
create index "eval_items_dataset_idx" on "app_private"."eval_items" ("dataset_id", "id");
create unique index "bsb_eval_items_source_key" on "app_private"."eval_items" ("dataset_id", "source_chat_id", "source_message_id") where "source_chat_id" is not null;
alter table "app_private"."eval_items" enable row level security;
revoke all on "app_private"."eval_items" from public, anon, authenticated;
grant all on "app_private"."eval_items" to service_role;

create table "app_private"."eval_runs" (
  "id" uuid primary key default gen_random_uuid(),
  "dataset_id" uuid not null references "app_private"."eval_datasets" ("id") on delete cascade,
  "tenant_id" uuid,
  "prompt_name" text not null,
  "prompt_version" integer not null constraint bsb_eval_runs_prompt_version_check check ("prompt_version" >= 1),
  "model" text not null,
  "config" jsonb not null default '{}'::jsonb constraint bsb_eval_runs_config_check check (jsonb_typeof("config") = 'object'),
  "scorers" jsonb not null default '[]'::jsonb constraint bsb_eval_runs_scorers_check check (jsonb_typeof("scorers") = 'array'),
  "scorer_hash" text,
  "split" text not null default 'main' constraint bsb_eval_runs_split_check check ("split" in ('main', 'holdout')),
  "status" text not null default 'running' constraint bsb_eval_runs_status_check check ("status" in ('running', 'completed', 'failed', 'cancelled')),
  "summary" jsonb,
  "created_at" timestamptz not null default now(),
  "finished_at" timestamptz
);
create index "eval_runs_dataset_idx" on "app_private"."eval_runs" ("dataset_id", "created_at" desc);
alter table "app_private"."eval_runs" enable row level security;
revoke all on "app_private"."eval_runs" from public, anon, authenticated;
grant all on "app_private"."eval_runs" to service_role;

create table "app_private"."eval_results" (
  "run_id" uuid not null references "app_private"."eval_runs" ("id") on delete cascade,
  "item_id" uuid not null references "app_private"."eval_items" ("id") on delete cascade,
  "output" text,
  "scores" jsonb not null default '{}'::jsonb constraint bsb_eval_results_scores_check check (jsonb_typeof("scores") = 'object'),
  "passed" boolean not null,
  "error" text,
  "latency_ms" integer constraint bsb_eval_results_latency_ms_check check ("latency_ms" >= 0),
  "created_at" timestamptz not null default now(),
  primary key ("run_id", "item_id")
);
create index "eval_results_item_idx" on "app_private"."eval_results" ("item_id");
alter table "app_private"."eval_results" enable row level security;
revoke all on "app_private"."eval_results" from public, anon, authenticated;
grant all on "app_private"."eval_results" to service_role;

-- Creates a dataset, or returns the one with that name for the tenant.
create or replace function "app_private"."create_eval_dataset"(name text, tenant uuid default null, description text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "app_private"."eval_datasets"%rowtype;
begin
  insert into "app_private"."eval_datasets" ("tenant_id", "name", "description")
  values (create_eval_dataset.tenant, create_eval_dataset.name, create_eval_dataset.description)
  on conflict ((coalesce("tenant_id"::text, '')), "name") do update set
    "description" = coalesce(excluded."description", "app_private"."eval_datasets"."description")
  returning * into v_row;
  return jsonb_build_object('id', v_row."id", 'tenant_id', v_row."tenant_id", 'name', v_row."name", 'description', v_row."description", 'created_at', v_row."created_at");
end;
$$;
revoke execute on function "app_private"."create_eval_dataset"(text, uuid, text) from public, anon, authenticated;
grant execute on function "app_private"."create_eval_dataset"(text, uuid, text) to service_role;

-- The dataset with that id, or null. The service role's caller compares its
-- tenant with the dataset's before it touches the items. It runs as invoker:
-- only the service role may call it, and the service role reads the table.
create or replace function "app_private"."get_eval_dataset"(dataset uuid)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "app_private"."eval_datasets"%rowtype;
begin
  select x.* into v_row from "app_private"."eval_datasets" x where x."id" = get_eval_dataset.dataset;
  if not found then
    return null;
  end if;
  return jsonb_build_object('id', v_row."id", 'tenant_id', v_row."tenant_id", 'name', v_row."name", 'description', v_row."description", 'created_at', v_row."created_at");
end;
$$;
revoke execute on function "app_private"."get_eval_dataset"(uuid) from public, anon, authenticated;
grant execute on function "app_private"."get_eval_dataset"(uuid) to service_role;

-- One page of a tenant's datasets (the system's when tenant is null), in name
-- order, each with its item count, run count and the time of its latest run.
-- after is the last name of the previous page. It runs as invoker for the same
-- reason as get_eval_dataset.
create or replace function "app_private"."list_eval_datasets"(tenant uuid default null, after text default null, max_rows integer default 50)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_size integer := least(greatest(coalesce(list_eval_datasets.max_rows, 50), 1), 200);
  v_items jsonb;
  v_more boolean;
begin
  select coalesce(jsonb_agg(n.item order by n.name), '[]'::jsonb) into v_items
  from (
    select x."name" as name, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'name', x."name", 'description', x."description", 'created_at', x."created_at") || jsonb_build_object(
      'item_count', (select count(*) from "app_private"."eval_items" i where i."dataset_id" = x."id"),
      'run_count', (select count(*) from "app_private"."eval_runs" r where r."dataset_id" = x."id"),
      'last_run_at', (select max(r."created_at") from "app_private"."eval_runs" r where r."dataset_id" = x."id")
    ) as item
    from "app_private"."eval_datasets" x
    where coalesce(x."tenant_id"::text, '') = coalesce(list_eval_datasets.tenant::text, '')
      and (list_eval_datasets.after is null or x."name" > list_eval_datasets.after)
    order by x."name"
    limit v_size + 1
  ) n;
  v_more := jsonb_array_length(v_items) > v_size;
  if v_more then
    v_items := v_items - v_size;
  end if;
  return jsonb_build_object(
    'items', v_items,
    'hasMore', v_more,
    'nextCursor', case when v_more then jsonb_build_array(v_items -> (v_size - 1) ->> 'name') else null end
  );
end;
$$;
revoke execute on function "app_private"."list_eval_datasets"(uuid, text, integer) from public, anon, authenticated;
grant execute on function "app_private"."list_eval_datasets"(uuid, text, integer) to service_role;

-- A tenant's datasets (the system's when tenant is null) as a keyset page (ADR
-- 1077), by name, each with its item count, run count and latest run. filters
-- is { id (a uuid or a list), search (name), sort (name, createdAt,
-- lastRunAt), direction, facet, count, limit, after, paged, total,
-- totalCap }. It runs as invoker: only the service role calls it.
create or replace function "app_private"."page_eval_datasets"(tenant uuid default null, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_eval_datasets.filters, '{}'::jsonb);
  v_search text := case when nullif(trim(v_filters ->> 'search'), '') is null then null
    else '%' || replace(replace(replace(trim(v_filters ->> 'search'), '\', '\\'), '%', '\%'), '_', '\_') || '%' end;
  v_limit integer := least(greatest(coalesce((v_filters ->> 'limit')::integer, 50), 1), 200);
  v_after jsonb := v_filters -> 'after';
  v_paged boolean := coalesce((v_filters ->> 'paged')::boolean, false);
  v_total_cap integer := least(greatest(coalesce((v_filters ->> 'totalCap')::integer, 10000), 1), 100000);
  v_items jsonb;
  v_more boolean;
  v_next jsonb;
  v_total integer;
  v_sort text := nullif(v_filters ->> 'sort', '');
  v_dir text := nullif(v_filters ->> 'direction', '');
  v_facet text := nullif(v_filters ->> 'facet', '');
  v_count boolean := coalesce((v_filters ->> 'count')::boolean, false);
  v_result jsonb;
begin
  if exists (
      select 1
      from jsonb_array_elements_text(
        case
          when jsonb_typeof(v_filters -> 'id') = 'array' then v_filters -> 'id'
          when jsonb_typeof(v_filters -> 'id') in ('string', 'number') then jsonb_build_array(v_filters -> 'id')
          else '[]'::jsonb
        end
      ) s
      where s !~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$'
    ) then
    raise exception 'id is a uuid' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  if v_count then
    select count(*) into v_total from (
      select 1 from "app_private"."eval_datasets" x
      where coalesce(x."tenant_id"::text, '') = coalesce(page_eval_datasets.tenant::text, '')
        and (
      not (
        v_filters -> 'id' is not null
        and jsonb_typeof(v_filters -> 'id') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'id') = 'array'
          and jsonb_array_length(v_filters -> 'id') = 0
        )
      )
      or x."id" = any((case
        when jsonb_typeof(v_filters -> 'id') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'id'))
        else array[v_filters ->> 'id']
      end)::uuid[])
    )
        and (v_search is null or x."name" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('name', 'createdAt', 'lastRunAt') then
    raise exception 'sort is one of name, createdAt, lastRunAt' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'name', x."name", 'description', x."description", 'created_at', x."created_at") || jsonb_build_object(
      'item_count', (select count(*) from "app_private"."eval_items" i where i."dataset_id" = x."id"),
      'run_count', (select count(*) from "app_private"."eval_runs" y where y."dataset_id" = x."id"),
      'last_run_at', (select max(y."created_at") from "app_private"."eval_runs" y where y."dataset_id" = x."id")
    ) as j, jsonb_build_array((x."name")::text, (x."id")::text) as k
    from (
      select * from "app_private"."eval_datasets" x
      where coalesce(x."tenant_id"::text, '') = coalesce(page_eval_datasets.tenant::text, '')
        and (
      not (
        v_filters -> 'id' is not null
        and jsonb_typeof(v_filters -> 'id') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'id') = 'array'
          and jsonb_array_length(v_filters -> 'id') = 0
        )
      )
      or x."id" = any((case
        when jsonb_typeof(v_filters -> 'id') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'id'))
        else array[v_filters ->> 'id']
      end)::uuid[])
    )
        and (v_search is null or x."name" ilike v_search)
        and (v_after is null or (x."name", x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by x."name" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'name', x."name", 'description', x."description", 'created_at', x."created_at") || jsonb_build_object(
      'item_count', (select count(*) from "app_private"."eval_items" i where i."dataset_id" = x."id"),
      'run_count', (select count(*) from "app_private"."eval_runs" y where y."dataset_id" = x."id"),
      'last_run_at', (select max(y."created_at") from "app_private"."eval_runs" y where y."dataset_id" = x."id")
    ) as j, jsonb_build_array((x."name")::text, (x."id")::text) as k
    from (
      select * from "app_private"."eval_datasets" x
      where coalesce(x."tenant_id"::text, '') = coalesce(page_eval_datasets.tenant::text, '')
        and (
      not (
        v_filters -> 'id' is not null
        and jsonb_typeof(v_filters -> 'id') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'id') = 'array'
          and jsonb_array_length(v_filters -> 'id') = 0
        )
      )
      or x."id" = any((case
        when jsonb_typeof(v_filters -> 'id') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'id'))
        else array[v_filters ->> 'id']
      end)::uuid[])
    )
        and (v_search is null or x."name" ilike v_search)
        and (v_after is null or (
          x."name" <= (v_after ->> 0)::text
          and (
            (x."name" < (v_after ->> 0)::text)
            or (x."name" = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."name" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'name', x."name", 'description', x."description", 'created_at', x."created_at") || jsonb_build_object(
      'item_count', (select count(*) from "app_private"."eval_items" i where i."dataset_id" = x."id"),
      'run_count', (select count(*) from "app_private"."eval_runs" y where y."dataset_id" = x."id"),
      'last_run_at', (select max(y."created_at") from "app_private"."eval_runs" y where y."dataset_id" = x."id")
    ) as j, jsonb_build_array((x."name")::text, (x."id")::text) as k
    from (
      select * from "app_private"."eval_datasets" x
      where coalesce(x."tenant_id"::text, '') = coalesce(page_eval_datasets.tenant::text, '')
        and (
      not (
        v_filters -> 'id' is not null
        and jsonb_typeof(v_filters -> 'id') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'id') = 'array'
          and jsonb_array_length(v_filters -> 'id') = 0
        )
      )
      or x."id" = any((case
        when jsonb_typeof(v_filters -> 'id') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'id'))
        else array[v_filters ->> 'id']
      end)::uuid[])
    )
        and (v_search is null or x."name" ilike v_search)
        and (v_after is null or (x."name", x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by x."name" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'name', x."name", 'description', x."description", 'created_at', x."created_at") || jsonb_build_object(
      'item_count', (select count(*) from "app_private"."eval_items" i where i."dataset_id" = x."id"),
      'run_count', (select count(*) from "app_private"."eval_runs" y where y."dataset_id" = x."id"),
      'last_run_at', (select max(y."created_at") from "app_private"."eval_runs" y where y."dataset_id" = x."id")
    ) as j, jsonb_build_array((x."name")::text, (x."id")::text) as k
    from (
      select * from "app_private"."eval_datasets" x
      where coalesce(x."tenant_id"::text, '') = coalesce(page_eval_datasets.tenant::text, '')
        and (
      not (
        v_filters -> 'id' is not null
        and jsonb_typeof(v_filters -> 'id') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'id') = 'array'
          and jsonb_array_length(v_filters -> 'id') = 0
        )
      )
      or x."id" = any((case
        when jsonb_typeof(v_filters -> 'id') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'id'))
        else array[v_filters ->> 'id']
      end)::uuid[])
    )
        and (v_search is null or x."name" ilike v_search)
        and (v_after is null or (
          x."name" <= (v_after ->> 0)::text
          and (
            (x."name" < (v_after ->> 0)::text)
            or (x."name" = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."name" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'name', x."name", 'description', x."description", 'created_at', x."created_at") || jsonb_build_object(
      'item_count', (select count(*) from "app_private"."eval_items" i where i."dataset_id" = x."id"),
      'run_count', (select count(*) from "app_private"."eval_runs" y where y."dataset_id" = x."id"),
      'last_run_at', (select max(y."created_at") from "app_private"."eval_runs" y where y."dataset_id" = x."id")
    ) as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "app_private"."eval_datasets" x
      where coalesce(x."tenant_id"::text, '') = coalesce(page_eval_datasets.tenant::text, '')
        and (
      not (
        v_filters -> 'id' is not null
        and jsonb_typeof(v_filters -> 'id') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'id') = 'array'
          and jsonb_array_length(v_filters -> 'id') = 0
        )
      )
      or x."id" = any((case
        when jsonb_typeof(v_filters -> 'id') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'id'))
        else array[v_filters ->> 'id']
      end)::uuid[])
    )
        and (v_search is null or x."name" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'name', x."name", 'description', x."description", 'created_at', x."created_at") || jsonb_build_object(
      'item_count', (select count(*) from "app_private"."eval_items" i where i."dataset_id" = x."id"),
      'run_count', (select count(*) from "app_private"."eval_runs" y where y."dataset_id" = x."id"),
      'last_run_at', (select max(y."created_at") from "app_private"."eval_runs" y where y."dataset_id" = x."id")
    ) as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "app_private"."eval_datasets" x
      where coalesce(x."tenant_id"::text, '') = coalesce(page_eval_datasets.tenant::text, '')
        and (
      not (
        v_filters -> 'id' is not null
        and jsonb_typeof(v_filters -> 'id') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'id') = 'array'
          and jsonb_array_length(v_filters -> 'id') = 0
        )
      )
      or x."id" = any((case
        when jsonb_typeof(v_filters -> 'id') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'id'))
        else array[v_filters ->> 'id']
      end)::uuid[])
    )
        and (v_search is null or x."name" ilike v_search)
        and (v_after is null or (
          x."created_at" <= (v_after ->> 0)::timestamptz
          and (
            (x."created_at" < (v_after ->> 0)::timestamptz)
            or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'lastRunAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'name', x."name", 'description', x."description", 'created_at', x."created_at") || jsonb_build_object(
      'item_count', (select count(*) from "app_private"."eval_items" i where i."dataset_id" = x."id"),
      'run_count', (select count(*) from "app_private"."eval_runs" y where y."dataset_id" = x."id"),
      'last_run_at', (select max(y."created_at") from "app_private"."eval_runs" y where y."dataset_id" = x."id")
    ) as j, jsonb_build_array((coalesce((select max(y."created_at") from "app_private"."eval_runs" y where y."dataset_id" = x."id"), 'epoch'::timestamptz))::text, (x."id")::text) as k
    from (
      select * from "app_private"."eval_datasets" x
      where coalesce(x."tenant_id"::text, '') = coalesce(page_eval_datasets.tenant::text, '')
        and (
      not (
        v_filters -> 'id' is not null
        and jsonb_typeof(v_filters -> 'id') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'id') = 'array'
          and jsonb_array_length(v_filters -> 'id') = 0
        )
      )
      or x."id" = any((case
        when jsonb_typeof(v_filters -> 'id') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'id'))
        else array[v_filters ->> 'id']
      end)::uuid[])
    )
        and (v_search is null or x."name" ilike v_search)
        and (v_after is null or (coalesce((select max(y."created_at") from "app_private"."eval_runs" y where y."dataset_id" = x."id"), 'epoch'::timestamptz), x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by coalesce((select max(y."created_at") from "app_private"."eval_runs" y where y."dataset_id" = x."id"), 'epoch'::timestamptz) asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'lastRunAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'name', x."name", 'description', x."description", 'created_at', x."created_at") || jsonb_build_object(
      'item_count', (select count(*) from "app_private"."eval_items" i where i."dataset_id" = x."id"),
      'run_count', (select count(*) from "app_private"."eval_runs" y where y."dataset_id" = x."id"),
      'last_run_at', (select max(y."created_at") from "app_private"."eval_runs" y where y."dataset_id" = x."id")
    ) as j, jsonb_build_array((coalesce((select max(y."created_at") from "app_private"."eval_runs" y where y."dataset_id" = x."id"), 'epoch'::timestamptz))::text, (x."id")::text) as k
    from (
      select * from "app_private"."eval_datasets" x
      where coalesce(x."tenant_id"::text, '') = coalesce(page_eval_datasets.tenant::text, '')
        and (
      not (
        v_filters -> 'id' is not null
        and jsonb_typeof(v_filters -> 'id') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'id') = 'array'
          and jsonb_array_length(v_filters -> 'id') = 0
        )
      )
      or x."id" = any((case
        when jsonb_typeof(v_filters -> 'id') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'id'))
        else array[v_filters ->> 'id']
      end)::uuid[])
    )
        and (v_search is null or x."name" ilike v_search)
        and (v_after is null or (
          coalesce((select max(y."created_at") from "app_private"."eval_runs" y where y."dataset_id" = x."id"), 'epoch'::timestamptz) <= (v_after ->> 0)::timestamptz
          and (
            (coalesce((select max(y."created_at") from "app_private"."eval_runs" y where y."dataset_id" = x."id"), 'epoch'::timestamptz) < (v_after ->> 0)::timestamptz)
            or (coalesce((select max(y."created_at") from "app_private"."eval_runs" y where y."dataset_id" = x."id"), 'epoch'::timestamptz) = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by coalesce((select max(y."created_at") from "app_private"."eval_runs" y where y."dataset_id" = x."id"), 'epoch'::timestamptz) desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "app_private"."eval_datasets" x
      where coalesce(x."tenant_id"::text, '') = coalesce(page_eval_datasets.tenant::text, '')
        and (
      not (
        v_filters -> 'id' is not null
        and jsonb_typeof(v_filters -> 'id') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'id') = 'array'
          and jsonb_array_length(v_filters -> 'id') = 0
        )
      )
      or x."id" = any((case
        when jsonb_typeof(v_filters -> 'id') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'id'))
        else array[v_filters ->> 'id']
      end)::uuid[])
    )
        and (v_search is null or x."name" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "app_private"."page_eval_datasets"(uuid, jsonb) from public, anon, authenticated;
grant execute on function "app_private"."page_eval_datasets"(uuid, jsonb) to service_role;

-- A tenant's runs (the system's when tenant is null) as a keyset page (ADR
-- 1077), newest first. filters is { datasetId (a uuid or a list), status,
-- model, promptName (a value or a list), search (prompt name, model), sort
-- (createdAt, finishedAt), direction, facet, count, limit, after,
-- paged, total, totalCap }.
create or replace function "app_private"."page_eval_runs"(tenant uuid default null, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_eval_runs.filters, '{}'::jsonb);
  v_search text := case when nullif(trim(v_filters ->> 'search'), '') is null then null
    else '%' || replace(replace(replace(trim(v_filters ->> 'search'), '\', '\\'), '%', '\%'), '_', '\_') || '%' end;
  v_limit integer := least(greatest(coalesce((v_filters ->> 'limit')::integer, 50), 1), 200);
  v_after jsonb := v_filters -> 'after';
  v_paged boolean := coalesce((v_filters ->> 'paged')::boolean, false);
  v_total_cap integer := least(greatest(coalesce((v_filters ->> 'totalCap')::integer, 10000), 1), 100000);
  v_items jsonb;
  v_more boolean;
  v_next jsonb;
  v_total integer;
  v_sort text := nullif(v_filters ->> 'sort', '');
  v_dir text := nullif(v_filters ->> 'direction', '');
  v_facet text := nullif(v_filters ->> 'facet', '');
  v_count boolean := coalesce((v_filters ->> 'count')::boolean, false);
  v_result jsonb;
begin
  if exists (
      select 1
      from jsonb_array_elements_text(
        case
          when jsonb_typeof(v_filters -> 'datasetId') = 'array' then v_filters -> 'datasetId'
          when jsonb_typeof(v_filters -> 'datasetId') in ('string', 'number') then jsonb_build_array(v_filters -> 'datasetId')
          else '[]'::jsonb
        end
      ) s
      where s !~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$'
    ) then
    raise exception 'datasetId is a uuid' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('status', 'model', 'promptName') then
      raise exception 'facet is one of status, model, promptName' using errcode = '22023', hint = 'AI_EVAL_INVALID';
    end if;
    with s as (
      select (case v_facet when 'status' then (x."status")::text when 'model' then (x."model")::text when 'promptName' then (x."prompt_name")::text end) as v
      from "app_private"."eval_runs" x
      where coalesce(x."tenant_id"::text, '') = coalesce(page_eval_runs.tenant::text, '')
        and (
      not (
        v_filters -> 'datasetId' is not null
        and jsonb_typeof(v_filters -> 'datasetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'datasetId') = 'array'
          and jsonb_array_length(v_filters -> 'datasetId') = 0
        )
      )
      or x."dataset_id" = any((case
        when jsonb_typeof(v_filters -> 'datasetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'datasetId'))
        else array[v_filters ->> 'datasetId']
      end)::uuid[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'model' is not null
        and jsonb_typeof(v_filters -> 'model') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'model') = 'array'
          and jsonb_array_length(v_filters -> 'model') = 0
        )
      )
      or (x."model")::text = any((case
        when jsonb_typeof(v_filters -> 'model') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'model'))
        else array[v_filters ->> 'model']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'promptName' is not null
        and jsonb_typeof(v_filters -> 'promptName') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'promptName') = 'array'
          and jsonb_array_length(v_filters -> 'promptName') = 0
        )
      )
      or (x."prompt_name")::text = any((case
        when jsonb_typeof(v_filters -> 'promptName') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'promptName'))
        else array[v_filters ->> 'promptName']
      end)::text[])
    )
        and (v_search is null or x."prompt_name" ilike v_search or x."model" ilike v_search)
      limit v_total_cap + 1
    )
    select jsonb_build_object('facet', v_facet, 'values', coalesce(jsonb_agg(jsonb_build_object('value', g.v, 'count', jsonb_build_object('value', g.n, 'exact', g.exact)) order by g.n desc, g.v), '[]'::jsonb))
    into v_result
    from (
      select s.v, count(*) as n, (select count(*) from s) <= v_total_cap as exact
      from s where s.v is not null group by s.v order by n desc, s.v limit 100
    ) g;
    return v_result;
  end if;
  if v_count then
    select count(*) into v_total from (
      select 1 from "app_private"."eval_runs" x
      where coalesce(x."tenant_id"::text, '') = coalesce(page_eval_runs.tenant::text, '')
        and (
      not (
        v_filters -> 'datasetId' is not null
        and jsonb_typeof(v_filters -> 'datasetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'datasetId') = 'array'
          and jsonb_array_length(v_filters -> 'datasetId') = 0
        )
      )
      or x."dataset_id" = any((case
        when jsonb_typeof(v_filters -> 'datasetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'datasetId'))
        else array[v_filters ->> 'datasetId']
      end)::uuid[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'model' is not null
        and jsonb_typeof(v_filters -> 'model') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'model') = 'array'
          and jsonb_array_length(v_filters -> 'model') = 0
        )
      )
      or (x."model")::text = any((case
        when jsonb_typeof(v_filters -> 'model') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'model'))
        else array[v_filters ->> 'model']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'promptName' is not null
        and jsonb_typeof(v_filters -> 'promptName') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'promptName') = 'array'
          and jsonb_array_length(v_filters -> 'promptName') = 0
        )
      )
      or (x."prompt_name")::text = any((case
        when jsonb_typeof(v_filters -> 'promptName') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'promptName'))
        else array[v_filters ->> 'promptName']
      end)::text[])
    )
        and (v_search is null or x."prompt_name" ilike v_search or x."model" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('createdAt', 'finishedAt') then
    raise exception 'sort is one of createdAt, finishedAt' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'dataset_id', x."dataset_id", 'tenant_id', x."tenant_id", 'prompt_name', x."prompt_name", 'prompt_version', x."prompt_version", 'model', x."model", 'config', x."config", 'scorers', x."scorers", 'scorer_hash', x."scorer_hash", 'split', x."split", 'status', x."status", 'summary', x."summary", 'created_at', x."created_at", 'finished_at', x."finished_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "app_private"."eval_runs" x
      where coalesce(x."tenant_id"::text, '') = coalesce(page_eval_runs.tenant::text, '')
        and (
      not (
        v_filters -> 'datasetId' is not null
        and jsonb_typeof(v_filters -> 'datasetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'datasetId') = 'array'
          and jsonb_array_length(v_filters -> 'datasetId') = 0
        )
      )
      or x."dataset_id" = any((case
        when jsonb_typeof(v_filters -> 'datasetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'datasetId'))
        else array[v_filters ->> 'datasetId']
      end)::uuid[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'model' is not null
        and jsonb_typeof(v_filters -> 'model') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'model') = 'array'
          and jsonb_array_length(v_filters -> 'model') = 0
        )
      )
      or (x."model")::text = any((case
        when jsonb_typeof(v_filters -> 'model') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'model'))
        else array[v_filters ->> 'model']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'promptName' is not null
        and jsonb_typeof(v_filters -> 'promptName') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'promptName') = 'array'
          and jsonb_array_length(v_filters -> 'promptName') = 0
        )
      )
      or (x."prompt_name")::text = any((case
        when jsonb_typeof(v_filters -> 'promptName') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'promptName'))
        else array[v_filters ->> 'promptName']
      end)::text[])
    )
        and (v_search is null or x."prompt_name" ilike v_search or x."model" ilike v_search)
        and (v_after is null or (
          x."created_at" >= (v_after ->> 0)::timestamptz
          and (
            (x."created_at" > (v_after ->> 0)::timestamptz)
            or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by x."created_at" asc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'dataset_id', x."dataset_id", 'tenant_id', x."tenant_id", 'prompt_name', x."prompt_name", 'prompt_version', x."prompt_version", 'model', x."model", 'config', x."config", 'scorers', x."scorers", 'scorer_hash', x."scorer_hash", 'split', x."split", 'status', x."status", 'summary', x."summary", 'created_at', x."created_at", 'finished_at', x."finished_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "app_private"."eval_runs" x
      where coalesce(x."tenant_id"::text, '') = coalesce(page_eval_runs.tenant::text, '')
        and (
      not (
        v_filters -> 'datasetId' is not null
        and jsonb_typeof(v_filters -> 'datasetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'datasetId') = 'array'
          and jsonb_array_length(v_filters -> 'datasetId') = 0
        )
      )
      or x."dataset_id" = any((case
        when jsonb_typeof(v_filters -> 'datasetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'datasetId'))
        else array[v_filters ->> 'datasetId']
      end)::uuid[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'model' is not null
        and jsonb_typeof(v_filters -> 'model') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'model') = 'array'
          and jsonb_array_length(v_filters -> 'model') = 0
        )
      )
      or (x."model")::text = any((case
        when jsonb_typeof(v_filters -> 'model') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'model'))
        else array[v_filters ->> 'model']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'promptName' is not null
        and jsonb_typeof(v_filters -> 'promptName') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'promptName') = 'array'
          and jsonb_array_length(v_filters -> 'promptName') = 0
        )
      )
      or (x."prompt_name")::text = any((case
        when jsonb_typeof(v_filters -> 'promptName') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'promptName'))
        else array[v_filters ->> 'promptName']
      end)::text[])
    )
        and (v_search is null or x."prompt_name" ilike v_search or x."model" ilike v_search)
        and (v_after is null or (x."created_at", x."id") < ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" desc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'dataset_id', x."dataset_id", 'tenant_id', x."tenant_id", 'prompt_name', x."prompt_name", 'prompt_version', x."prompt_version", 'model', x."model", 'config', x."config", 'scorers', x."scorers", 'scorer_hash', x."scorer_hash", 'split', x."split", 'status', x."status", 'summary', x."summary", 'created_at', x."created_at", 'finished_at', x."finished_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "app_private"."eval_runs" x
      where coalesce(x."tenant_id"::text, '') = coalesce(page_eval_runs.tenant::text, '')
        and (
      not (
        v_filters -> 'datasetId' is not null
        and jsonb_typeof(v_filters -> 'datasetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'datasetId') = 'array'
          and jsonb_array_length(v_filters -> 'datasetId') = 0
        )
      )
      or x."dataset_id" = any((case
        when jsonb_typeof(v_filters -> 'datasetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'datasetId'))
        else array[v_filters ->> 'datasetId']
      end)::uuid[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'model' is not null
        and jsonb_typeof(v_filters -> 'model') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'model') = 'array'
          and jsonb_array_length(v_filters -> 'model') = 0
        )
      )
      or (x."model")::text = any((case
        when jsonb_typeof(v_filters -> 'model') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'model'))
        else array[v_filters ->> 'model']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'promptName' is not null
        and jsonb_typeof(v_filters -> 'promptName') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'promptName') = 'array'
          and jsonb_array_length(v_filters -> 'promptName') = 0
        )
      )
      or (x."prompt_name")::text = any((case
        when jsonb_typeof(v_filters -> 'promptName') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'promptName'))
        else array[v_filters ->> 'promptName']
      end)::text[])
    )
        and (v_search is null or x."prompt_name" ilike v_search or x."model" ilike v_search)
        and (v_after is null or (
          x."created_at" >= (v_after ->> 0)::timestamptz
          and (
            (x."created_at" > (v_after ->> 0)::timestamptz)
            or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by x."created_at" asc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'dataset_id', x."dataset_id", 'tenant_id', x."tenant_id", 'prompt_name', x."prompt_name", 'prompt_version', x."prompt_version", 'model', x."model", 'config', x."config", 'scorers', x."scorers", 'scorer_hash', x."scorer_hash", 'split', x."split", 'status', x."status", 'summary', x."summary", 'created_at', x."created_at", 'finished_at', x."finished_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "app_private"."eval_runs" x
      where coalesce(x."tenant_id"::text, '') = coalesce(page_eval_runs.tenant::text, '')
        and (
      not (
        v_filters -> 'datasetId' is not null
        and jsonb_typeof(v_filters -> 'datasetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'datasetId') = 'array'
          and jsonb_array_length(v_filters -> 'datasetId') = 0
        )
      )
      or x."dataset_id" = any((case
        when jsonb_typeof(v_filters -> 'datasetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'datasetId'))
        else array[v_filters ->> 'datasetId']
      end)::uuid[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'model' is not null
        and jsonb_typeof(v_filters -> 'model') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'model') = 'array'
          and jsonb_array_length(v_filters -> 'model') = 0
        )
      )
      or (x."model")::text = any((case
        when jsonb_typeof(v_filters -> 'model') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'model'))
        else array[v_filters ->> 'model']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'promptName' is not null
        and jsonb_typeof(v_filters -> 'promptName') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'promptName') = 'array'
          and jsonb_array_length(v_filters -> 'promptName') = 0
        )
      )
      or (x."prompt_name")::text = any((case
        when jsonb_typeof(v_filters -> 'promptName') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'promptName'))
        else array[v_filters ->> 'promptName']
      end)::text[])
    )
        and (v_search is null or x."prompt_name" ilike v_search or x."model" ilike v_search)
        and (v_after is null or (x."created_at", x."id") < ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" desc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'finishedAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'dataset_id', x."dataset_id", 'tenant_id', x."tenant_id", 'prompt_name', x."prompt_name", 'prompt_version', x."prompt_version", 'model', x."model", 'config', x."config", 'scorers', x."scorers", 'scorer_hash', x."scorer_hash", 'split', x."split", 'status', x."status", 'summary', x."summary", 'created_at', x."created_at", 'finished_at', x."finished_at") as j, jsonb_build_array((coalesce(x."finished_at", 'epoch'::timestamptz))::text, (x."id")::text) as k
    from (
      select * from "app_private"."eval_runs" x
      where coalesce(x."tenant_id"::text, '') = coalesce(page_eval_runs.tenant::text, '')
        and (
      not (
        v_filters -> 'datasetId' is not null
        and jsonb_typeof(v_filters -> 'datasetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'datasetId') = 'array'
          and jsonb_array_length(v_filters -> 'datasetId') = 0
        )
      )
      or x."dataset_id" = any((case
        when jsonb_typeof(v_filters -> 'datasetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'datasetId'))
        else array[v_filters ->> 'datasetId']
      end)::uuid[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'model' is not null
        and jsonb_typeof(v_filters -> 'model') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'model') = 'array'
          and jsonb_array_length(v_filters -> 'model') = 0
        )
      )
      or (x."model")::text = any((case
        when jsonb_typeof(v_filters -> 'model') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'model'))
        else array[v_filters ->> 'model']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'promptName' is not null
        and jsonb_typeof(v_filters -> 'promptName') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'promptName') = 'array'
          and jsonb_array_length(v_filters -> 'promptName') = 0
        )
      )
      or (x."prompt_name")::text = any((case
        when jsonb_typeof(v_filters -> 'promptName') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'promptName'))
        else array[v_filters ->> 'promptName']
      end)::text[])
    )
        and (v_search is null or x."prompt_name" ilike v_search or x."model" ilike v_search)
        and (v_after is null or (
          coalesce(x."finished_at", 'epoch'::timestamptz) >= (v_after ->> 0)::timestamptz
          and (
            (coalesce(x."finished_at", 'epoch'::timestamptz) > (v_after ->> 0)::timestamptz)
            or (coalesce(x."finished_at", 'epoch'::timestamptz) = (v_after ->> 0)::timestamptz and x."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by coalesce(x."finished_at", 'epoch'::timestamptz) asc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'finishedAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'dataset_id', x."dataset_id", 'tenant_id', x."tenant_id", 'prompt_name', x."prompt_name", 'prompt_version', x."prompt_version", 'model', x."model", 'config', x."config", 'scorers', x."scorers", 'scorer_hash', x."scorer_hash", 'split', x."split", 'status', x."status", 'summary', x."summary", 'created_at', x."created_at", 'finished_at', x."finished_at") as j, jsonb_build_array((coalesce(x."finished_at", 'epoch'::timestamptz))::text, (x."id")::text) as k
    from (
      select * from "app_private"."eval_runs" x
      where coalesce(x."tenant_id"::text, '') = coalesce(page_eval_runs.tenant::text, '')
        and (
      not (
        v_filters -> 'datasetId' is not null
        and jsonb_typeof(v_filters -> 'datasetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'datasetId') = 'array'
          and jsonb_array_length(v_filters -> 'datasetId') = 0
        )
      )
      or x."dataset_id" = any((case
        when jsonb_typeof(v_filters -> 'datasetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'datasetId'))
        else array[v_filters ->> 'datasetId']
      end)::uuid[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'model' is not null
        and jsonb_typeof(v_filters -> 'model') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'model') = 'array'
          and jsonb_array_length(v_filters -> 'model') = 0
        )
      )
      or (x."model")::text = any((case
        when jsonb_typeof(v_filters -> 'model') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'model'))
        else array[v_filters ->> 'model']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'promptName' is not null
        and jsonb_typeof(v_filters -> 'promptName') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'promptName') = 'array'
          and jsonb_array_length(v_filters -> 'promptName') = 0
        )
      )
      or (x."prompt_name")::text = any((case
        when jsonb_typeof(v_filters -> 'promptName') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'promptName'))
        else array[v_filters ->> 'promptName']
      end)::text[])
    )
        and (v_search is null or x."prompt_name" ilike v_search or x."model" ilike v_search)
        and (v_after is null or (coalesce(x."finished_at", 'epoch'::timestamptz), x."id") < ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by coalesce(x."finished_at", 'epoch'::timestamptz) desc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "app_private"."eval_runs" x
      where coalesce(x."tenant_id"::text, '') = coalesce(page_eval_runs.tenant::text, '')
        and (
      not (
        v_filters -> 'datasetId' is not null
        and jsonb_typeof(v_filters -> 'datasetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'datasetId') = 'array'
          and jsonb_array_length(v_filters -> 'datasetId') = 0
        )
      )
      or x."dataset_id" = any((case
        when jsonb_typeof(v_filters -> 'datasetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'datasetId'))
        else array[v_filters ->> 'datasetId']
      end)::uuid[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'model' is not null
        and jsonb_typeof(v_filters -> 'model') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'model') = 'array'
          and jsonb_array_length(v_filters -> 'model') = 0
        )
      )
      or (x."model")::text = any((case
        when jsonb_typeof(v_filters -> 'model') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'model'))
        else array[v_filters ->> 'model']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'promptName' is not null
        and jsonb_typeof(v_filters -> 'promptName') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'promptName') = 'array'
          and jsonb_array_length(v_filters -> 'promptName') = 0
        )
      )
      or (x."prompt_name")::text = any((case
        when jsonb_typeof(v_filters -> 'promptName') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'promptName'))
        else array[v_filters ->> 'promptName']
      end)::text[])
    )
        and (v_search is null or x."prompt_name" ilike v_search or x."model" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "app_private"."page_eval_runs"(uuid, jsonb) from public, anon, authenticated;
grant execute on function "app_private"."page_eval_runs"(uuid, jsonb) to service_role;

-- Adds items, each an object with input and optionally expected, metadata and
-- split (main or holdout). Returns the number added; a dataset holds at most 5000.
create or replace function "app_private"."create_eval_items"(dataset uuid, items jsonb)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_count integer;
begin
  if not exists (select 1 from "app_private"."eval_datasets" x where x."id" = create_eval_items.dataset) then
    raise exception 'No eval dataset %', create_eval_items.dataset using errcode = 'P0002', hint = 'AI_EVAL_DATASET_NOT_FOUND';
  end if;
  if jsonb_typeof(create_eval_items.items) is distinct from 'array' then
    raise exception 'items must be a JSON array' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  if exists (select 1 from jsonb_array_elements(create_eval_items.items) e where jsonb_typeof(e.value) <> 'object' or not (e.value ? 'input')) then
    raise exception 'every item needs an input' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  if exists (select 1 from jsonb_array_elements(create_eval_items.items) e where coalesce(e.value ->> 'split', 'main') not in ('main', 'holdout')) then
    raise exception 'split must be main or holdout' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  if (select count(*) from "app_private"."eval_items" x where x."dataset_id" = create_eval_items.dataset) + jsonb_array_length(create_eval_items.items) > 5000 then
    raise exception 'A dataset holds at most 5000 items' using errcode = '54000', hint = 'AI_EVAL_DATASET_FULL';
  end if;
  insert into "app_private"."eval_items" ("dataset_id", "input", "expected", "metadata", "split")
  select create_eval_items.dataset, e.value -> 'input', e.value -> 'expected', coalesce(e.value -> 'metadata', '{}'::jsonb), coalesce(e.value ->> 'split', 'main')
  from jsonb_array_elements(create_eval_items.items) e;
  get diagnostics v_count = row_count;
  return v_count;
end;
$$;
revoke execute on function "app_private"."create_eval_items"(uuid, jsonb) from public, anon, authenticated;
grant execute on function "app_private"."create_eval_items"(uuid, jsonb) to service_role;

-- Needs the ai-chat block, which is not installed here.
create or replace function "app_private"."create_eval_items_from_feedback"(dataset uuid, rating integer default -1, since timestamptz default null, max_rows integer default 100)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
begin
  raise exception 'create_eval_items_from_feedback needs the ai-chat block' using errcode = '55000', hint = 'AI_EVAL_FEEDBACK_UNAVAILABLE';
end;
$$;
revoke execute on function "app_private"."create_eval_items_from_feedback"(uuid, integer, timestamptz, integer) from public, anon, authenticated;
grant execute on function "app_private"."create_eval_items_from_feedback"(uuid, integer, timestamptz, integer) to service_role;

-- The items of a dataset in id order after the given id. With pending_run,
-- only the items of that run's split that it has no result for yet, so a job
-- can resume.
create or replace function "app_private"."list_eval_items"(dataset uuid, pending_run uuid default null, after uuid default null, max_rows integer default 100)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', p."id", 'dataset_id', p."dataset_id", 'input', p."input", 'expected', p."expected", 'metadata', p."metadata", 'source_chat_id', p."source_chat_id", 'source_message_id', p."source_message_id", 'split', p."split", 'created_at', p."created_at") order by p."id"), '[]'::jsonb)
    from (
      select x.* from "app_private"."eval_items" x
      where x."dataset_id" = list_eval_items.dataset
        and (list_eval_items.after is null or x."id" > list_eval_items.after)
        and (list_eval_items.pending_run is null or (
          x."split" = (select y."split" from "app_private"."eval_runs" y where y."id" = list_eval_items.pending_run)
          and not exists (
            select 1 from "app_private"."eval_results" y where y."run_id" = list_eval_items.pending_run and y."item_id" = x."id"
          )
        ))
      order by x."id"
      limit least(greatest(coalesce(list_eval_items.max_rows, 100), 1), 1000)
    ) p
  );
end;
$$;
revoke execute on function "app_private"."list_eval_items"(uuid, uuid, uuid, integer) from public, anon, authenticated;
grant execute on function "app_private"."list_eval_items"(uuid, uuid, uuid, integer) to service_role;

-- Starts a run of a dataset against one prompt version and model. config
-- holds what else decides the output (provider, temperature, topP,
-- maxOutputTokens, seed), so a compare can tell runs apart. scorers describes
-- the scorers the run uses and is kept with it, with a hash compare checks. An
-- llm_judge scorer needs a judgeModel other than the model under test, since a
-- model never grades itself. split is the part of the dataset the run covers.
-- calibration refuses an llm_judge scorer whose latest calibration is below its
-- minAgreementBps or has fewer labels than its minItems (20 without one).

create or replace function "app_private"."create_eval_run"(dataset uuid, prompt_name text, prompt_version integer, model text, scorers jsonb default '[]'::jsonb, config jsonb default '{}'::jsonb, split text default 'main', calibration jsonb default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_dataset "app_private"."eval_datasets"%rowtype;
  v_row "app_private"."eval_runs"%rowtype;
  v_scorers jsonb := coalesce(create_eval_run.scorers, '[]'::jsonb);
  v_config jsonb := coalesce(create_eval_run.config, '{}'::jsonb);
begin
  select x.* into v_dataset from "app_private"."eval_datasets" x where x."id" = create_eval_run.dataset;
  if not found then
    raise exception 'No eval dataset %', create_eval_run.dataset using errcode = 'P0002', hint = 'AI_EVAL_DATASET_NOT_FOUND';
  end if;
  if jsonb_typeof(v_scorers) <> 'array' or jsonb_typeof(v_config) <> 'object' then
    raise exception 'scorers must be a JSON array and config a JSON object' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  if exists (
    select 1 from jsonb_array_elements(v_scorers) e
    where e.value ->> 'kind' = 'llm_judge' and coalesce(e.value ->> 'judgeModel', '') = ''
  ) then
    raise exception 'An llm_judge scorer needs a judgeModel' using errcode = '22023', hint = 'AI_EVAL_JUDGE_INVALID';
  end if;
  if exists (
    select 1 from jsonb_array_elements(v_scorers) e
    where e.value ->> 'kind' = 'llm_judge' and e.value ->> 'judgeModel' = create_eval_run.model
  ) then
    raise exception 'The judge model % is the model under test', create_eval_run.model using errcode = '22023', hint = 'AI_EVAL_JUDGE_INVALID';
  end if;
  if coalesce(create_eval_run.split, 'main') not in ('main', 'holdout') then
    raise exception 'split must be main or holdout' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  if create_eval_run.calibration is not null then
    if jsonb_typeof(create_eval_run.calibration) <> 'object' or jsonb_typeof(create_eval_run.calibration -> 'minAgreementBps') is distinct from 'number' then
      raise exception 'calibration needs a minAgreementBps' using errcode = '22023', hint = 'AI_EVAL_INVALID';
    end if;
    if exists (
      select 1 from jsonb_array_elements(v_scorers) e
      where e.value ->> 'kind' = 'llm_judge' and not exists (
        select 1 from (
          select k."agreement_bps" as agreement, k."items" as labelled
          from "app_private"."eval_calibrations" k
          where k."scorer_hash" = encode(extensions.digest(e.value::text, 'sha256'), 'hex')
            and (k."tenant_id" is null or k."tenant_id" = v_dataset."tenant_id")
          order by k."created_at" desc limit 1
        ) latest
        where latest.agreement >= (create_eval_run.calibration ->> 'minAgreementBps')::numeric
          and latest.labelled >= coalesce((create_eval_run.calibration ->> 'minItems')::numeric, 20)
      )
    ) then
      raise exception 'An llm_judge scorer has no calibration that meets the requirement' using errcode = '22023', hint = 'AI_EVAL_JUDGE_UNCALIBRATED';
    end if;
  end if;
  insert into "app_private"."eval_runs" ("dataset_id", "tenant_id", "prompt_name", "prompt_version", "model", "config", "scorers", "scorer_hash", "split")
  values (create_eval_run.dataset, v_dataset."tenant_id", create_eval_run.prompt_name, create_eval_run.prompt_version, create_eval_run.model, v_config, v_scorers, encode(extensions.digest(v_scorers::text, 'sha256'), 'hex'), coalesce(create_eval_run.split, 'main'))
  returning * into v_row;
  return jsonb_build_object('id', v_row."id", 'dataset_id', v_row."dataset_id", 'tenant_id', v_row."tenant_id", 'prompt_name', v_row."prompt_name", 'prompt_version', v_row."prompt_version", 'model', v_row."model", 'config', v_row."config", 'scorers', v_row."scorers", 'scorer_hash', v_row."scorer_hash", 'split', v_row."split", 'status', v_row."status", 'summary', v_row."summary", 'created_at', v_row."created_at", 'finished_at', v_row."finished_at");
end;
$$;
revoke execute on function "app_private"."create_eval_run"(uuid, text, integer, text, jsonb, jsonb, text, jsonb) from public, anon, authenticated;
grant execute on function "app_private"."create_eval_run"(uuid, text, integer, text, jsonb, jsonb, text, jsonb) to service_role;

-- Stores the output and scores of one item in a running run, replacing an
-- earlier result so a retried job is safe. scores maps a scorer name to
-- { score, passed, reason }; the result passes when there is no error and
-- every scorer passed.
create or replace function "app_private"."record_eval_result"(run uuid, item uuid, output text default null, scores jsonb default '{}'::jsonb, error text default null, latency_ms integer default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_run "app_private"."eval_runs"%rowtype;
  v_row "app_private"."eval_results"%rowtype;
  v_scores jsonb := coalesce(record_eval_result.scores, '{}'::jsonb);
begin
  select x.* into v_run from "app_private"."eval_runs" x where x."id" = record_eval_result.run;
  if not found then
    raise exception 'No eval run %', record_eval_result.run using errcode = 'P0002', hint = 'AI_EVAL_RUN_NOT_FOUND';
  end if;
  if v_run."status" <> 'running' then
    raise exception 'Eval run % is closed', record_eval_result.run using errcode = '55000', hint = 'AI_EVAL_RUN_CLOSED';
  end if;
  if not exists (select 1 from "app_private"."eval_items" x where x."id" = record_eval_result.item and x."dataset_id" = v_run."dataset_id") then
    raise exception 'No eval item %', record_eval_result.item using errcode = 'P0002', hint = 'AI_EVAL_ITEM_NOT_FOUND';
  end if;
  if jsonb_typeof(v_scores) <> 'object' then
    raise exception 'scores must be a JSON object' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  insert into "app_private"."eval_results" ("run_id", "item_id", "output", "scores", "passed", "error", "latency_ms")
  values (record_eval_result.run, record_eval_result.item, record_eval_result.output, v_scores,
    record_eval_result.error is null and not exists (select 1 from jsonb_each(v_scores) e where (e.value ->> 'passed') is distinct from 'true'),
    record_eval_result.error, record_eval_result.latency_ms)
  on conflict ("run_id", "item_id") do update set
    "output" = excluded."output", "scores" = excluded."scores", "passed" = excluded."passed",
    "error" = excluded."error", "latency_ms" = excluded."latency_ms", "created_at" = now()
  returning * into v_row;
  return jsonb_build_object('run_id', v_row."run_id", 'item_id', v_row."item_id", 'output', v_row."output", 'scores', v_row."scores", 'passed', v_row."passed", 'error', v_row."error", 'latency_ms', v_row."latency_ms", 'created_at', v_row."created_at");
end;
$$;
revoke execute on function "app_private"."record_eval_result"(uuid, uuid, text, jsonb, text, integer) from public, anon, authenticated;
grant execute on function "app_private"."record_eval_result"(uuid, uuid, text, jsonb, text, integer) to service_role;

-- The totals of a run: results, passed, failed, errored, the pass rate and the
-- average score and pass rate per scorer.
create or replace function "app_private"."eval_run_summary"(run uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'total', count(*),
    'passed', count(*) filter (where x."passed"),
    'failed', count(*) filter (where not x."passed" and x."error" is null),
    'errored', count(*) filter (where x."error" is not null),
    'passRate', coalesce(round(avg(case when x."passed" then 1 else 0 end), 4), 0),
    'scorers', coalesce((
      select jsonb_object_agg(t.name, jsonb_build_object('avg', t.mean, 'passRate', t.rate))
      from (
        select e.key as name, round(avg((e.value ->> 'score')::numeric), 4) as mean,
          round(avg(case when (e.value ->> 'passed') = 'true' then 1 else 0 end), 4) as rate
        from "app_private"."eval_results" y, jsonb_each(y."scores") e
        where y."run_id" = eval_run_summary.run
        group by e.key
      ) t
    ), '{}'::jsonb)
  )
  from "app_private"."eval_results" x where x."run_id" = eval_run_summary.run;
$$;
revoke execute on function "app_private"."eval_run_summary"(uuid) from public, anon, authenticated;
grant execute on function "app_private"."eval_run_summary"(uuid) to service_role;

-- Closes a running run (completed, failed or cancelled) and stores its summary.
create or replace function "app_private"."finish_eval_run"(run uuid, status text default 'completed')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "app_private"."eval_runs"%rowtype;
begin
  if finish_eval_run.status not in ('completed', 'failed', 'cancelled') then
    raise exception 'status must be completed, failed or cancelled' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  update "app_private"."eval_runs" x set "status" = finish_eval_run.status, "summary" = "app_private"."eval_run_summary"(finish_eval_run.run), "finished_at" = now()
  where x."id" = finish_eval_run.run and x."status" = 'running'
  returning * into v_row;
  if not found then
    select x.* into v_row from "app_private"."eval_runs" x where x."id" = finish_eval_run.run;
    if not found then
      raise exception 'No eval run %', finish_eval_run.run using errcode = 'P0002', hint = 'AI_EVAL_RUN_NOT_FOUND';
    end if;
  end if;
  return jsonb_build_object('id', v_row."id", 'dataset_id', v_row."dataset_id", 'tenant_id', v_row."tenant_id", 'prompt_name', v_row."prompt_name", 'prompt_version', v_row."prompt_version", 'model', v_row."model", 'config', v_row."config", 'scorers', v_row."scorers", 'scorer_hash', v_row."scorer_hash", 'split', v_row."split", 'status', v_row."status", 'summary', v_row."summary", 'created_at', v_row."created_at", 'finished_at', v_row."finished_at");
end;
$$;
revoke execute on function "app_private"."finish_eval_run"(uuid, text) from public, anon, authenticated;
grant execute on function "app_private"."finish_eval_run"(uuid, text) to service_role;

create or replace function "app_private"."get_eval_run"(run uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "app_private"."eval_runs"%rowtype;
begin
  select x.* into v_row from "app_private"."eval_runs" x where x."id" = get_eval_run.run;
  if not found then
    return null;
  end if;
  return jsonb_build_object('id', v_row."id", 'dataset_id', v_row."dataset_id", 'tenant_id', v_row."tenant_id", 'prompt_name', v_row."prompt_name", 'prompt_version', v_row."prompt_version", 'model', v_row."model", 'config', v_row."config", 'scorers', v_row."scorers", 'scorer_hash', v_row."scorer_hash", 'split', v_row."split", 'status', v_row."status", 'summary', v_row."summary", 'created_at', v_row."created_at", 'finished_at', v_row."finished_at");
end;
$$;
revoke execute on function "app_private"."get_eval_run"(uuid) from public, anon, authenticated;
grant execute on function "app_private"."get_eval_run"(uuid) to service_role;

-- The runs of a dataset, newest first.
create or replace function "app_private"."list_eval_runs"(dataset uuid, max_rows integer default 50)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', p."id", 'dataset_id', p."dataset_id", 'tenant_id', p."tenant_id", 'prompt_name', p."prompt_name", 'prompt_version', p."prompt_version", 'model', p."model", 'config', p."config", 'scorers', p."scorers", 'scorer_hash', p."scorer_hash", 'split', p."split", 'status', p."status", 'summary', p."summary", 'created_at', p."created_at", 'finished_at', p."finished_at") order by p."created_at" desc), '[]'::jsonb)
    from (
      select x.* from "app_private"."eval_runs" x where x."dataset_id" = list_eval_runs.dataset
      order by x."created_at" desc limit least(greatest(coalesce(list_eval_runs.max_rows, 100), 1), 1000)
    ) p
  );
end;
$$;
revoke execute on function "app_private"."list_eval_runs"(uuid, integer) from public, anon, authenticated;
grant execute on function "app_private"."list_eval_runs"(uuid, integer) to service_role;

-- The results of a run in item order after the given item, optionally only
-- the ones that did not pass.
create or replace function "app_private"."list_eval_results"(run uuid, only_failed boolean default false, after uuid default null, max_rows integer default 100)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  return (
    select coalesce(jsonb_agg(jsonb_build_object('run_id', p."run_id", 'item_id', p."item_id", 'output', p."output", 'scores', p."scores", 'passed', p."passed", 'error', p."error", 'latency_ms', p."latency_ms", 'created_at', p."created_at") order by p."item_id"), '[]'::jsonb)
    from (
      select x.* from "app_private"."eval_results" x
      where x."run_id" = list_eval_results.run
        and (not coalesce(list_eval_results.only_failed, false) or not x."passed")
        and (list_eval_results.after is null or x."item_id" > list_eval_results.after)
      order by x."item_id" limit least(greatest(coalesce(list_eval_results.max_rows, 100), 1), 1000)
    ) p
  );
end;
$$;
revoke execute on function "app_private"."list_eval_results"(uuid, boolean, uuid, integer) from public, anon, authenticated;
grant execute on function "app_private"."list_eval_results"(uuid, boolean, uuid, integer) to service_role;

-- Compares two runs of the same dataset. An item regressed when the base run
-- passed it and the candidate did not, or, with score_drop, when its average
-- score fell by more than that. It improved on the reverse. Items only one run
-- has a result for count as missing. Runs compare only under the same sampling
-- (temperature, topP, maxOutputTokens, seed), split and scorers: a
-- difference is refused unless allow_mismatch is true, and mismatches names
-- each one either way. The model and provider may differ, since that is what
-- a compare usually tests.

create or replace function "app_private"."compare_eval_runs"(base uuid, candidate uuid, score_drop numeric default null, allow_mismatch boolean default false)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_base "app_private"."eval_runs"%rowtype;
  v_candidate "app_private"."eval_runs"%rowtype;
  v_base_summary jsonb;
  v_candidate_summary jsonb;
  v_mismatches jsonb;
begin
  select x.* into v_base from "app_private"."eval_runs" x where x."id" = compare_eval_runs.base;
  if not found then
    raise exception 'No eval run %', compare_eval_runs.base using errcode = 'P0002', hint = 'AI_EVAL_RUN_NOT_FOUND';
  end if;
  select x.* into v_candidate from "app_private"."eval_runs" x where x."id" = compare_eval_runs.candidate;
  if not found then
    raise exception 'No eval run %', compare_eval_runs.candidate using errcode = 'P0002', hint = 'AI_EVAL_RUN_NOT_FOUND';
  end if;
  if v_base."dataset_id" <> v_candidate."dataset_id" then
    raise exception 'Runs belong to different datasets' using errcode = '22023', hint = 'AI_EVAL_RUN_MISMATCH';
  end if;
  select coalesce(jsonb_agg(k.key order by k.key), '[]'::jsonb) into v_mismatches
  from (
    select c.key from unnest(array['temperature', 'topP', 'maxOutputTokens', 'seed']) as c(key)
    where v_base."config" -> c.key is distinct from v_candidate."config" -> c.key
    union all
    select 'split' where v_base."split" <> v_candidate."split"
    union all
    select 'scorers'
    where coalesce(v_base."scorer_hash", encode(extensions.digest(v_base."scorers"::text, 'sha256'), 'hex'))
      is distinct from coalesce(v_candidate."scorer_hash", encode(extensions.digest(v_candidate."scorers"::text, 'sha256'), 'hex'))
  ) k;
  if jsonb_array_length(v_mismatches) > 0 and not coalesce(compare_eval_runs.allow_mismatch, false) then
    raise exception 'The runs differ in %; pass allow_mismatch to compare them anyway', v_mismatches::text using errcode = '22023', hint = 'AI_EVAL_RUN_MISMATCH';
  end if;
  v_base_summary := "app_private"."eval_run_summary"(compare_eval_runs.base);
  v_candidate_summary := "app_private"."eval_run_summary"(compare_eval_runs.candidate);
  return (
    with joined as materialized (
      select coalesce(b."item_id", c."item_id") as item,
        b."passed" as base_passed, c."passed" as candidate_passed,
        (select avg((e.value ->> 'score')::numeric) from jsonb_each(b."scores") e) as base_score, (select avg((e.value ->> 'score')::numeric) from jsonb_each(c."scores") e) as candidate_score,
        b."output" as base_output, c."output" as candidate_output
      from (select * from "app_private"."eval_results" where "run_id" = compare_eval_runs.base) b
      full join (select * from "app_private"."eval_results" where "run_id" = compare_eval_runs.candidate) c on c."item_id" = b."item_id"
    ), tagged as (
      select j.*, case
        when j.base_passed is null or j.candidate_passed is null then 'missing'
        when j.base_passed and not j.candidate_passed then 'regression'
        when not j.base_passed and j.candidate_passed then 'improvement'
        when compare_eval_runs.score_drop is not null and j.base_score - j.candidate_score > compare_eval_runs.score_drop then 'regression'
        when compare_eval_runs.score_drop is not null and j.candidate_score - j.base_score > compare_eval_runs.score_drop then 'improvement'
        else 'unchanged' end as kind
      from joined j
    )
    select jsonb_build_object(
      'base', v_base_summary,
      'candidate', v_candidate_summary,
      'mismatches', v_mismatches,
      'pass_rate_delta', round(coalesce((v_candidate_summary ->> 'passRate')::numeric, 0) - coalesce((v_base_summary ->> 'passRate')::numeric, 0), 4),
      'regressions', coalesce(jsonb_agg(jsonb_build_object('item_id', t.item, 'base_score', t.base_score, 'candidate_score', t.candidate_score, 'base_output', t.base_output, 'candidate_output', t.candidate_output) order by t.item) filter (where t.kind = 'regression'), '[]'::jsonb),
      'improvements', coalesce(jsonb_agg(jsonb_build_object('item_id', t.item, 'base_score', t.base_score, 'candidate_score', t.candidate_score) order by t.item) filter (where t.kind = 'improvement'), '[]'::jsonb),
      'unchanged', count(*) filter (where t.kind = 'unchanged'),
      'missing', count(*) filter (where t.kind = 'missing')
    )
    from tagged t
  );
end;
$$;
revoke execute on function "app_private"."compare_eval_runs"(uuid, uuid, numeric, boolean) from public, anon, authenticated;
grant execute on function "app_private"."compare_eval_runs"(uuid, uuid, numeric, boolean) to service_role;

-- How well a scorer agrees with people, one row per check. scorer_hash is the
-- hash of the whole scorer description, so a changed rubric, threshold or judge
-- model starts without one.
create table "app_private"."eval_calibrations" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid,
  "scorer" jsonb not null constraint bsb_eval_calibrations_scorer_check check (jsonb_typeof("scorer") = 'object'),
  "scorer_hash" text not null,
  "items" integer not null constraint bsb_eval_calibrations_items_check check ("items" >= 1),
  "agreed" integer not null constraint bsb_eval_calibrations_check check ("agreed" >= 0 and "agreed" <= "items"),
  "false_passes" integer not null constraint bsb_eval_calibrations_false_passes_check check ("false_passes" >= 0),
  "false_fails" integer not null constraint bsb_eval_calibrations_false_fails_check check ("false_fails" >= 0),
  "agreement_bps" integer not null constraint bsb_eval_calibrations_agreement_bps_check check ("agreement_bps" >= 0 and "agreement_bps" <= 10000),
  "created_at" timestamptz not null default now()
);
create index "eval_calibrations_scorer_idx" on "app_private"."eval_calibrations" ("tenant_id", "scorer_hash", "created_at" desc);
alter table "app_private"."eval_calibrations" enable row level security;
revoke all on "app_private"."eval_calibrations" from public, anon, authenticated;
grant all on "app_private"."eval_calibrations" to service_role;

-- A monitor scores sample_bps of the finished ai-chat runs. It keeps no prompt
-- and no answer: the run holds those, under that chat's own access and
-- retention.
create table "app_private"."eval_monitors" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid,
  "name" text not null constraint bsb_eval_monitors_name_check check ("name" ~ '^[a-z0-9][a-z0-9_.:/-]{0,127}$'),
  "agent_id" text,
  "sample_bps" integer not null constraint bsb_eval_monitors_sample_bps_check check ("sample_bps" >= 1 and "sample_bps" <= 10000),
  "scorers" jsonb not null constraint bsb_eval_monitors_scorers_check check (jsonb_typeof("scorers") = 'array'),
  "alert_below_bps" integer constraint bsb_eval_monitors_alert_below_bps_check check ("alert_below_bps" >= 1 and "alert_below_bps" <= 10000),
  "window_size" integer not null default 100 constraint bsb_eval_monitors_window_size_check check ("window_size" >= 20 and "window_size" <= 1000),
  "enabled" boolean not null default true,
  "notified_status" text not null default 'ok' constraint bsb_eval_monitors_notified_status_check check ("notified_status" in ('ok', 'failing')),
  "created_at" timestamptz not null default now()
);
create unique index "bsb_eval_monitors_key" on "app_private"."eval_monitors" ((coalesce("tenant_id"::text, '')), "name");
create index "eval_monitors_tenant_idx" on "app_private"."eval_monitors" ("tenant_id");
alter table "app_private"."eval_monitors" enable row level security;
revoke all on "app_private"."eval_monitors" from public, anon, authenticated;
grant all on "app_private"."eval_monitors" to service_role;

create table "app_private"."eval_monitor_scores" (
  "monitor_id" uuid not null references "app_private"."eval_monitors" ("id") on delete cascade,
  "run_id" uuid not null,
  "scores" jsonb not null default '{}'::jsonb constraint bsb_eval_monitor_scores_scores_check check (jsonb_typeof("scores") = 'object'),
  "passed" boolean not null,
  "error" text,
  "created_at" timestamptz not null default now(),
  primary key ("monitor_id", "run_id")
);
create index "eval_monitor_scores_recent_idx" on "app_private"."eval_monitor_scores" ("monitor_id", "created_at" desc);
alter table "app_private"."eval_monitor_scores" enable row level security;
revoke all on "app_private"."eval_monitor_scores" from public, anon, authenticated;
grant all on "app_private"."eval_monitor_scores" to service_role;

-- Stores how a scorer did against human labels. labels is an array of objects
-- with expected (the person's verdict) and actual (the scorer's).
create or replace function "app_private"."record_eval_calibration"(scorer jsonb, labels jsonb, tenant uuid default null)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "app_private"."eval_calibrations"%rowtype;
  v_items integer;
  v_false_passes integer;
  v_false_fails integer;
begin
  if jsonb_typeof(record_eval_calibration.scorer) is distinct from 'object' or jsonb_typeof(record_eval_calibration.labels) is distinct from 'array' then
    raise exception 'scorer must be a JSON object and labels a JSON array' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  if exists (
    select 1 from jsonb_array_elements(record_eval_calibration.labels) e
    where jsonb_typeof(e.value -> 'expected') is distinct from 'boolean' or jsonb_typeof(e.value -> 'actual') is distinct from 'boolean'
  ) or jsonb_array_length(record_eval_calibration.labels) = 0 then
    raise exception 'every label needs an expected and an actual verdict' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  select count(*),
    count(*) filter (where e.value -> 'actual' = 'true'::jsonb and e.value -> 'expected' = 'false'::jsonb),
    count(*) filter (where e.value -> 'actual' = 'false'::jsonb and e.value -> 'expected' = 'true'::jsonb)
  into v_items, v_false_passes, v_false_fails
  from jsonb_array_elements(record_eval_calibration.labels) e;
  insert into "app_private"."eval_calibrations" ("tenant_id", "scorer", "scorer_hash", "items", "agreed", "false_passes", "false_fails", "agreement_bps")
  values (record_eval_calibration.tenant, record_eval_calibration.scorer, encode(extensions.digest(record_eval_calibration.scorer::text, 'sha256'), 'hex'),
    v_items, v_items - v_false_passes - v_false_fails, v_false_passes, v_false_fails,
    floor((v_items - v_false_passes - v_false_fails) * 10000.0 / v_items)::integer)
  returning * into v_row;
  return jsonb_build_object('id', v_row."id", 'tenant_id', v_row."tenant_id", 'scorer', v_row."scorer", 'scorer_hash', v_row."scorer_hash", 'items', v_row."items", 'agreed', v_row."agreed", 'false_passes', v_row."false_passes", 'false_fails', v_row."false_fails", 'agreement_bps', v_row."agreement_bps", 'created_at', v_row."created_at");
end;
$$;
revoke execute on function "app_private"."record_eval_calibration"(jsonb, jsonb, uuid) from public, anon, authenticated;
grant execute on function "app_private"."record_eval_calibration"(jsonb, jsonb, uuid) to service_role;

-- The latest calibration of exactly this scorer that a tenant may use: its own
-- or the system's. Null when there is none.
create or replace function "app_private"."get_eval_calibration"(scorer jsonb, tenant uuid default null)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "app_private"."eval_calibrations"%rowtype;
begin
  select x.* into v_row from "app_private"."eval_calibrations" x
  where x."scorer_hash" = encode(extensions.digest(get_eval_calibration.scorer::text, 'sha256'), 'hex')
    and (x."tenant_id" is null or x."tenant_id" = get_eval_calibration.tenant)
  order by x."created_at" desc limit 1;
  if not found then
    return null;
  end if;
  return jsonb_build_object('id', v_row."id", 'tenant_id', v_row."tenant_id", 'scorer', v_row."scorer", 'scorer_hash', v_row."scorer_hash", 'items', v_row."items", 'agreed', v_row."agreed", 'false_passes', v_row."false_passes", 'false_fails', v_row."false_fails", 'agreement_bps', v_row."agreement_bps", 'created_at', v_row."created_at");
end;
$$;
revoke execute on function "app_private"."get_eval_calibration"(jsonb, uuid) from public, anon, authenticated;
grant execute on function "app_private"."get_eval_calibration"(jsonb, uuid) to service_role;

-- Creates a monitor for a tenant's runs (every tenant's without one), or
-- changes the one with that name. A new threshold or scorer keeps its scores.
create or replace function "app_private"."upsert_eval_monitor"(name text, sample_bps integer, scorers jsonb, tenant uuid default null, agent text default null, alert_below_bps integer default null, window_size integer default 100, enabled boolean default true, calibration jsonb default null)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "app_private"."eval_monitors"%rowtype;
begin
  if jsonb_typeof(upsert_eval_monitor.scorers) is distinct from 'array' or jsonb_array_length(upsert_eval_monitor.scorers) = 0 then
    raise exception 'scorers must be a JSON array with a scorer' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  if exists (
    select 1 from jsonb_array_elements(upsert_eval_monitor.scorers) e
    where e.value ->> 'kind' = 'llm_judge' and coalesce(e.value ->> 'judgeModel', '') = ''
  ) then
    raise exception 'An llm_judge scorer needs a judgeModel' using errcode = '22023', hint = 'AI_EVAL_JUDGE_INVALID';
  end if;
  if upsert_eval_monitor.calibration is not null then
    if jsonb_typeof(upsert_eval_monitor.calibration) <> 'object' or jsonb_typeof(upsert_eval_monitor.calibration -> 'minAgreementBps') is distinct from 'number' then
      raise exception 'calibration needs a minAgreementBps' using errcode = '22023', hint = 'AI_EVAL_INVALID';
    end if;
    if exists (
      select 1 from jsonb_array_elements(upsert_eval_monitor.scorers) e
      where e.value ->> 'kind' = 'llm_judge' and not exists (
        select 1 from (
          select k."agreement_bps" as agreement, k."items" as labelled
          from "app_private"."eval_calibrations" k
          where k."scorer_hash" = encode(extensions.digest(e.value::text, 'sha256'), 'hex')
            and (k."tenant_id" is null or k."tenant_id" = upsert_eval_monitor.tenant)
          order by k."created_at" desc limit 1
        ) latest
        where latest.agreement >= (upsert_eval_monitor.calibration ->> 'minAgreementBps')::numeric
          and latest.labelled >= coalesce((upsert_eval_monitor.calibration ->> 'minItems')::numeric, 20)
      )
    ) then
      raise exception 'An llm_judge scorer has no calibration that meets the requirement' using errcode = '22023', hint = 'AI_EVAL_JUDGE_UNCALIBRATED';
    end if;
  end if;
  insert into "app_private"."eval_monitors" ("tenant_id", "name", "agent_id", "sample_bps", "scorers", "alert_below_bps", "window_size", "enabled")
  values (upsert_eval_monitor.tenant, upsert_eval_monitor.name, upsert_eval_monitor.agent, upsert_eval_monitor.sample_bps, upsert_eval_monitor.scorers, upsert_eval_monitor.alert_below_bps, coalesce(upsert_eval_monitor.window_size, 100), coalesce(upsert_eval_monitor.enabled, true))
  on conflict ((coalesce("tenant_id"::text, '')), "name") do update set
    "agent_id" = excluded."agent_id", "sample_bps" = excluded."sample_bps", "scorers" = excluded."scorers",
    "alert_below_bps" = excluded."alert_below_bps", "window_size" = excluded."window_size", "enabled" = excluded."enabled"
  returning * into v_row;
  return jsonb_build_object('id', v_row."id", 'tenant_id', v_row."tenant_id", 'name', v_row."name", 'agent_id', v_row."agent_id", 'sample_bps', v_row."sample_bps", 'scorers', v_row."scorers", 'alert_below_bps', v_row."alert_below_bps", 'window_size', v_row."window_size", 'enabled', v_row."enabled", 'notified_status', v_row."notified_status", 'created_at', v_row."created_at");
end;
$$;
revoke execute on function "app_private"."upsert_eval_monitor"(text, integer, jsonb, uuid, text, integer, integer, boolean, jsonb) from public, anon, authenticated;
grant execute on function "app_private"."upsert_eval_monitor"(text, integer, jsonb, uuid, text, integer, integer, boolean, jsonb) to service_role;

create or replace function "app_private"."get_eval_monitor"(monitor uuid)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "app_private"."eval_monitors"%rowtype;
begin
  select x.* into v_row from "app_private"."eval_monitors" x where x."id" = get_eval_monitor.monitor;
  if not found then
    return null;
  end if;
  return jsonb_build_object('id', v_row."id", 'tenant_id', v_row."tenant_id", 'name', v_row."name", 'agent_id', v_row."agent_id", 'sample_bps', v_row."sample_bps", 'scorers', v_row."scorers", 'alert_below_bps', v_row."alert_below_bps", 'window_size', v_row."window_size", 'enabled', v_row."enabled", 'notified_status', v_row."notified_status", 'created_at', v_row."created_at");
end;
$$;
revoke execute on function "app_private"."get_eval_monitor"(uuid) from public, anon, authenticated;
grant execute on function "app_private"."get_eval_monitor"(uuid) to service_role;

-- A tenant's monitors (the system's without one), by name.
create or replace function "app_private"."list_eval_monitors"(tenant uuid default null, max_rows integer default 200)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_column
begin
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', p."id", 'tenant_id', p."tenant_id", 'name', p."name", 'agent_id', p."agent_id", 'sample_bps', p."sample_bps", 'scorers', p."scorers", 'alert_below_bps', p."alert_below_bps", 'window_size', p."window_size", 'enabled', p."enabled", 'notified_status', p."notified_status", 'created_at', p."created_at") order by p."name", p."id"), '[]'::jsonb)
    from (
      select x.* from "app_private"."eval_monitors" x
      where coalesce(x."tenant_id"::text, '') = coalesce(list_eval_monitors.tenant::text, '')
      order by x."name", x."id"
      limit least(greatest(coalesce(list_eval_monitors.max_rows, 200), 1), 1000)
    ) p
  );
end;
$$;
revoke execute on function "app_private"."list_eval_monitors"(uuid, integer) from public, anon, authenticated;
grant execute on function "app_private"."list_eval_monitors"(uuid, integer) to service_role;

-- Needs the ai-chat block with the parent of each message.
create or replace function "app_private"."list_eval_monitor_samples"(monitor uuid, max_rows integer default 50)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
begin
  raise exception 'list_eval_monitor_samples needs the ai-chat block' using errcode = '55000', hint = 'AI_EVAL_MONITOR_UNAVAILABLE';
end;
$$;
revoke execute on function "app_private"."list_eval_monitor_samples"(uuid, integer) from public, anon, authenticated;
grant execute on function "app_private"."list_eval_monitor_samples"(uuid, integer) to service_role;

-- Stores the scores of one run. A retry replaces them. The run passes when
-- there is no error and every scorer passed.
create or replace function "app_private"."record_eval_monitor_score"(monitor uuid, run uuid, scores jsonb default '{}'::jsonb, error text default null)
returns void
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_scores jsonb := coalesce(record_eval_monitor_score.scores, '{}'::jsonb);
begin
  if not exists (select 1 from "app_private"."eval_monitors" x where x."id" = record_eval_monitor_score.monitor) then
    raise exception 'No eval monitor %', record_eval_monitor_score.monitor using errcode = 'P0002', hint = 'AI_EVAL_MONITOR_NOT_FOUND';
  end if;
  if jsonb_typeof(v_scores) <> 'object' then
    raise exception 'scores must be a JSON object' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  insert into "app_private"."eval_monitor_scores" ("monitor_id", "run_id", "scores", "passed", "error")
  values (record_eval_monitor_score.monitor, record_eval_monitor_score.run, v_scores,
    record_eval_monitor_score.error is null and not exists (select 1 from jsonb_each(v_scores) e where (e.value ->> 'passed') is distinct from 'true'),
    record_eval_monitor_score.error)
  on conflict ("monitor_id", "run_id") do update set
    "scores" = excluded."scores", "passed" = excluded."passed", "error" = excluded."error";
end;
$$;
revoke execute on function "app_private"."record_eval_monitor_score"(uuid, uuid, jsonb, text) from public, anon, authenticated;
grant execute on function "app_private"."record_eval_monitor_score"(uuid, uuid, jsonb, text) to service_role;

-- The pass rate over a monitor's latest window_size scored runs. A run whose
-- scoring failed counts as errored and not toward the rate. status is pending
-- below 20 scores, failing under alert_below_bps and ok otherwise.
create or replace function "app_private"."get_eval_monitor_health"(monitor uuid)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_monitor "app_private"."eval_monitors"%rowtype;
  v_scored integer;
  v_passed integer;
  v_errored integer;
  v_rate integer;
begin
  select x.* into v_monitor from "app_private"."eval_monitors" x where x."id" = get_eval_monitor_health.monitor;
  if not found then
    raise exception 'No eval monitor %', get_eval_monitor_health.monitor using errcode = 'P0002', hint = 'AI_EVAL_MONITOR_NOT_FOUND';
  end if;
  select count(*) filter (where w."error" is null), count(*) filter (where w."passed"), count(*) filter (where w."error" is not null)
  into v_scored, v_passed, v_errored
  from (
    select x.* from "app_private"."eval_monitor_scores" x where x."monitor_id" = v_monitor."id"
    order by x."created_at" desc limit v_monitor."window_size"
  ) w;
  v_rate := case when v_scored > 0 then floor(v_passed * 10000.0 / v_scored)::integer end;
  return jsonb_build_object(
    'scored', v_scored,
    'passed', v_passed,
    'errored', v_errored,
    'pass_rate_bps', v_rate,
    'status', case
      when v_scored < 20 then 'pending'
      when v_monitor."alert_below_bps" is not null and v_rate < v_monitor."alert_below_bps" then 'failing'
      else 'ok' end,
    'notified_status', v_monitor."notified_status"
  );
end;
$$;
revoke execute on function "app_private"."get_eval_monitor_health"(uuid) from public, anon, authenticated;
grant execute on function "app_private"."get_eval_monitor_health"(uuid) to service_role;

-- Records that people were told about a monitor's status, so a job that was
-- stopped before it could tell them tries again.
create or replace function "app_private"."acknowledge_eval_monitor_status"(monitor uuid, status text)
returns void
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
begin
  if acknowledge_eval_monitor_status.status not in ('ok', 'failing') then
    raise exception 'status must be ok or failing' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  update "app_private"."eval_monitors" x set "notified_status" = acknowledge_eval_monitor_status.status
  where x."id" = acknowledge_eval_monitor_status.monitor;
  if not found then
    raise exception 'No eval monitor %', acknowledge_eval_monitor_status.monitor using errcode = 'P0002', hint = 'AI_EVAL_MONITOR_NOT_FOUND';
  end if;
end;
$$;
revoke execute on function "app_private"."acknowledge_eval_monitor_status"(uuid, text) from public, anon, authenticated;
grant execute on function "app_private"."acknowledge_eval_monitor_status"(uuid, text) to service_role;

-- ==== schema app_private: data supabase/better-supabase-data/900_better_supabase_182_ai_evals.sql
-- better-supabase module: ai-evals
-- @bsb-block-data ai-evals
-- @bsb-hash sha256:897a6593f7fe28e47e0970dc6530a04a5c0600f6d6d4131e3fcad3d00556f8be
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('ai-evals', 3, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== api schema: schema supabase/schemas/900_better_supabase_182_ai_evals.sql
-- better-supabase module: ai-evals
-- @bsb-block ai-evals@3 managed
-- @bsb-hash sha256:a6d8acf249f0449dbc27bb5a46049d0c09332d331585dae2520e16b5def3a3e6
-- Evaluation datasets of inputs and expected outputs (imported or taken from rated ai-chat replies), runs against a prompt version and model, a score per scorer and item, and a regression compare between two runs. A judge is calibrated against human labels, and a monitor scores a sample of finished ai-chat runs. Only the service role reads and writes them.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Evaluation datasets and runs. A dataset holds items (an input and, when
-- known, the expected output); a run replays the items against one prompt
-- version and model and keeps a score per scorer for each item. Inputs and
-- outputs can hold user content, so only the service role reads and writes
-- them.
create table "better_supabase"."eval_datasets" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid,
  "name" text not null constraint bsb_eval_datasets_name_check check ("name" ~ '^[a-z0-9][a-z0-9_.:/-]{0,127}$'),
  "description" text constraint bsb_eval_datasets_description_check check (length("description") <= 2000),
  "created_at" timestamptz not null default now()
);
create unique index "bsb_eval_datasets_key" on "better_supabase"."eval_datasets" ((coalesce("tenant_id"::text, '')), "name");
alter table "better_supabase"."eval_datasets" enable row level security;
revoke all on "better_supabase"."eval_datasets" from public, anon, authenticated;
grant all on "better_supabase"."eval_datasets" to service_role;

create table "better_supabase"."eval_items" (
  "id" uuid primary key default gen_random_uuid(),
  "dataset_id" uuid not null references "better_supabase"."eval_datasets" ("id") on delete cascade,
  "input" jsonb not null,
  "expected" jsonb,
  "metadata" jsonb not null default '{}'::jsonb constraint bsb_eval_items_metadata_check check (jsonb_typeof("metadata") = 'object'),
  "source_chat_id" text,
  "source_message_id" text,
  "split" text not null default 'main' constraint bsb_eval_items_split_check check ("split" in ('main', 'holdout')),
  "created_at" timestamptz not null default now()
);
create index "eval_items_dataset_idx" on "better_supabase"."eval_items" ("dataset_id", "id");
create unique index "bsb_eval_items_source_key" on "better_supabase"."eval_items" ("dataset_id", "source_chat_id", "source_message_id") where "source_chat_id" is not null;
alter table "better_supabase"."eval_items" enable row level security;
revoke all on "better_supabase"."eval_items" from public, anon, authenticated;
grant all on "better_supabase"."eval_items" to service_role;

create table "better_supabase"."eval_runs" (
  "id" uuid primary key default gen_random_uuid(),
  "dataset_id" uuid not null references "better_supabase"."eval_datasets" ("id") on delete cascade,
  "tenant_id" uuid,
  "prompt_name" text not null,
  "prompt_version" integer not null constraint bsb_eval_runs_prompt_version_check check ("prompt_version" >= 1),
  "model" text not null,
  "config" jsonb not null default '{}'::jsonb constraint bsb_eval_runs_config_check check (jsonb_typeof("config") = 'object'),
  "scorers" jsonb not null default '[]'::jsonb constraint bsb_eval_runs_scorers_check check (jsonb_typeof("scorers") = 'array'),
  "scorer_hash" text,
  "split" text not null default 'main' constraint bsb_eval_runs_split_check check ("split" in ('main', 'holdout')),
  "status" text not null default 'running' constraint bsb_eval_runs_status_check check ("status" in ('running', 'completed', 'failed', 'cancelled')),
  "summary" jsonb,
  "created_at" timestamptz not null default now(),
  "finished_at" timestamptz
);
create index "eval_runs_dataset_idx" on "better_supabase"."eval_runs" ("dataset_id", "created_at" desc);
alter table "better_supabase"."eval_runs" enable row level security;
revoke all on "better_supabase"."eval_runs" from public, anon, authenticated;
grant all on "better_supabase"."eval_runs" to service_role;

create table "better_supabase"."eval_results" (
  "run_id" uuid not null references "better_supabase"."eval_runs" ("id") on delete cascade,
  "item_id" uuid not null references "better_supabase"."eval_items" ("id") on delete cascade,
  "output" text,
  "scores" jsonb not null default '{}'::jsonb constraint bsb_eval_results_scores_check check (jsonb_typeof("scores") = 'object'),
  "passed" boolean not null,
  "error" text,
  "latency_ms" integer constraint bsb_eval_results_latency_ms_check check ("latency_ms" >= 0),
  "created_at" timestamptz not null default now(),
  primary key ("run_id", "item_id")
);
create index "eval_results_item_idx" on "better_supabase"."eval_results" ("item_id");
alter table "better_supabase"."eval_results" enable row level security;
revoke all on "better_supabase"."eval_results" from public, anon, authenticated;
grant all on "better_supabase"."eval_results" to service_role;

-- Creates a dataset, or returns the one with that name for the tenant.
create or replace function "better_supabase"."create_eval_dataset"(name text, tenant uuid default null, description text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."eval_datasets"%rowtype;
begin
  insert into "better_supabase"."eval_datasets" ("tenant_id", "name", "description")
  values (create_eval_dataset.tenant, create_eval_dataset.name, create_eval_dataset.description)
  on conflict ((coalesce("tenant_id"::text, '')), "name") do update set
    "description" = coalesce(excluded."description", "better_supabase"."eval_datasets"."description")
  returning * into v_row;
  return jsonb_build_object('id', v_row."id", 'tenant_id', v_row."tenant_id", 'name', v_row."name", 'description', v_row."description", 'created_at', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."create_eval_dataset"(text, uuid, text) from public, anon, authenticated;
grant execute on function "better_supabase"."create_eval_dataset"(text, uuid, text) to service_role;

-- The dataset with that id, or null. The service role's caller compares its
-- tenant with the dataset's before it touches the items. It runs as invoker:
-- only the service role may call it, and the service role reads the table.
create or replace function "better_supabase"."get_eval_dataset"(dataset uuid)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."eval_datasets"%rowtype;
begin
  select x.* into v_row from "better_supabase"."eval_datasets" x where x."id" = get_eval_dataset.dataset;
  if not found then
    return null;
  end if;
  return jsonb_build_object('id', v_row."id", 'tenant_id', v_row."tenant_id", 'name', v_row."name", 'description', v_row."description", 'created_at', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."get_eval_dataset"(uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."get_eval_dataset"(uuid) to service_role;

-- One page of a tenant's datasets (the system's when tenant is null), in name
-- order, each with its item count, run count and the time of its latest run.
-- after is the last name of the previous page. It runs as invoker for the same
-- reason as get_eval_dataset.
create or replace function "better_supabase"."list_eval_datasets"(tenant uuid default null, after text default null, max_rows integer default 50)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_size integer := least(greatest(coalesce(list_eval_datasets.max_rows, 50), 1), 200);
  v_items jsonb;
  v_more boolean;
begin
  select coalesce(jsonb_agg(n.item order by n.name), '[]'::jsonb) into v_items
  from (
    select x."name" as name, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'name', x."name", 'description', x."description", 'created_at', x."created_at") || jsonb_build_object(
      'item_count', (select count(*) from "better_supabase"."eval_items" i where i."dataset_id" = x."id"),
      'run_count', (select count(*) from "better_supabase"."eval_runs" r where r."dataset_id" = x."id"),
      'last_run_at', (select max(r."created_at") from "better_supabase"."eval_runs" r where r."dataset_id" = x."id")
    ) as item
    from "better_supabase"."eval_datasets" x
    where coalesce(x."tenant_id"::text, '') = coalesce(list_eval_datasets.tenant::text, '')
      and (list_eval_datasets.after is null or x."name" > list_eval_datasets.after)
    order by x."name"
    limit v_size + 1
  ) n;
  v_more := jsonb_array_length(v_items) > v_size;
  if v_more then
    v_items := v_items - v_size;
  end if;
  return jsonb_build_object(
    'items', v_items,
    'hasMore', v_more,
    'nextCursor', case when v_more then jsonb_build_array(v_items -> (v_size - 1) ->> 'name') else null end
  );
end;
$$;
revoke execute on function "better_supabase"."list_eval_datasets"(uuid, text, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."list_eval_datasets"(uuid, text, integer) to service_role;

-- A tenant's datasets (the system's when tenant is null) as a keyset page (ADR
-- 1077), by name, each with its item count, run count and latest run. filters
-- is { id (a uuid or a list), search (name), sort (name, createdAt,
-- lastRunAt), direction, facet, count, limit, after, paged, total,
-- totalCap }. It runs as invoker: only the service role calls it.
create or replace function "better_supabase"."page_eval_datasets"(tenant uuid default null, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_eval_datasets.filters, '{}'::jsonb);
  v_search text := case when nullif(trim(v_filters ->> 'search'), '') is null then null
    else '%' || replace(replace(replace(trim(v_filters ->> 'search'), '\', '\\'), '%', '\%'), '_', '\_') || '%' end;
  v_limit integer := least(greatest(coalesce((v_filters ->> 'limit')::integer, 50), 1), 200);
  v_after jsonb := v_filters -> 'after';
  v_paged boolean := coalesce((v_filters ->> 'paged')::boolean, false);
  v_total_cap integer := least(greatest(coalesce((v_filters ->> 'totalCap')::integer, 10000), 1), 100000);
  v_items jsonb;
  v_more boolean;
  v_next jsonb;
  v_total integer;
  v_sort text := nullif(v_filters ->> 'sort', '');
  v_dir text := nullif(v_filters ->> 'direction', '');
  v_facet text := nullif(v_filters ->> 'facet', '');
  v_count boolean := coalesce((v_filters ->> 'count')::boolean, false);
  v_result jsonb;
begin
  if exists (
      select 1
      from jsonb_array_elements_text(
        case
          when jsonb_typeof(v_filters -> 'id') = 'array' then v_filters -> 'id'
          when jsonb_typeof(v_filters -> 'id') in ('string', 'number') then jsonb_build_array(v_filters -> 'id')
          else '[]'::jsonb
        end
      ) s
      where s !~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$'
    ) then
    raise exception 'id is a uuid' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  if v_count then
    select count(*) into v_total from (
      select 1 from "better_supabase"."eval_datasets" x
      where coalesce(x."tenant_id"::text, '') = coalesce(page_eval_datasets.tenant::text, '')
        and (
      not (
        v_filters -> 'id' is not null
        and jsonb_typeof(v_filters -> 'id') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'id') = 'array'
          and jsonb_array_length(v_filters -> 'id') = 0
        )
      )
      or x."id" = any((case
        when jsonb_typeof(v_filters -> 'id') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'id'))
        else array[v_filters ->> 'id']
      end)::uuid[])
    )
        and (v_search is null or x."name" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('name', 'createdAt', 'lastRunAt') then
    raise exception 'sort is one of name, createdAt, lastRunAt' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'name', x."name", 'description', x."description", 'created_at', x."created_at") || jsonb_build_object(
      'item_count', (select count(*) from "better_supabase"."eval_items" i where i."dataset_id" = x."id"),
      'run_count', (select count(*) from "better_supabase"."eval_runs" y where y."dataset_id" = x."id"),
      'last_run_at', (select max(y."created_at") from "better_supabase"."eval_runs" y where y."dataset_id" = x."id")
    ) as j, jsonb_build_array((x."name")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."eval_datasets" x
      where coalesce(x."tenant_id"::text, '') = coalesce(page_eval_datasets.tenant::text, '')
        and (
      not (
        v_filters -> 'id' is not null
        and jsonb_typeof(v_filters -> 'id') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'id') = 'array'
          and jsonb_array_length(v_filters -> 'id') = 0
        )
      )
      or x."id" = any((case
        when jsonb_typeof(v_filters -> 'id') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'id'))
        else array[v_filters ->> 'id']
      end)::uuid[])
    )
        and (v_search is null or x."name" ilike v_search)
        and (v_after is null or (x."name", x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by x."name" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'name', x."name", 'description', x."description", 'created_at', x."created_at") || jsonb_build_object(
      'item_count', (select count(*) from "better_supabase"."eval_items" i where i."dataset_id" = x."id"),
      'run_count', (select count(*) from "better_supabase"."eval_runs" y where y."dataset_id" = x."id"),
      'last_run_at', (select max(y."created_at") from "better_supabase"."eval_runs" y where y."dataset_id" = x."id")
    ) as j, jsonb_build_array((x."name")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."eval_datasets" x
      where coalesce(x."tenant_id"::text, '') = coalesce(page_eval_datasets.tenant::text, '')
        and (
      not (
        v_filters -> 'id' is not null
        and jsonb_typeof(v_filters -> 'id') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'id') = 'array'
          and jsonb_array_length(v_filters -> 'id') = 0
        )
      )
      or x."id" = any((case
        when jsonb_typeof(v_filters -> 'id') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'id'))
        else array[v_filters ->> 'id']
      end)::uuid[])
    )
        and (v_search is null or x."name" ilike v_search)
        and (v_after is null or (
          x."name" <= (v_after ->> 0)::text
          and (
            (x."name" < (v_after ->> 0)::text)
            or (x."name" = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."name" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'name', x."name", 'description', x."description", 'created_at', x."created_at") || jsonb_build_object(
      'item_count', (select count(*) from "better_supabase"."eval_items" i where i."dataset_id" = x."id"),
      'run_count', (select count(*) from "better_supabase"."eval_runs" y where y."dataset_id" = x."id"),
      'last_run_at', (select max(y."created_at") from "better_supabase"."eval_runs" y where y."dataset_id" = x."id")
    ) as j, jsonb_build_array((x."name")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."eval_datasets" x
      where coalesce(x."tenant_id"::text, '') = coalesce(page_eval_datasets.tenant::text, '')
        and (
      not (
        v_filters -> 'id' is not null
        and jsonb_typeof(v_filters -> 'id') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'id') = 'array'
          and jsonb_array_length(v_filters -> 'id') = 0
        )
      )
      or x."id" = any((case
        when jsonb_typeof(v_filters -> 'id') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'id'))
        else array[v_filters ->> 'id']
      end)::uuid[])
    )
        and (v_search is null or x."name" ilike v_search)
        and (v_after is null or (x."name", x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by x."name" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'name', x."name", 'description', x."description", 'created_at', x."created_at") || jsonb_build_object(
      'item_count', (select count(*) from "better_supabase"."eval_items" i where i."dataset_id" = x."id"),
      'run_count', (select count(*) from "better_supabase"."eval_runs" y where y."dataset_id" = x."id"),
      'last_run_at', (select max(y."created_at") from "better_supabase"."eval_runs" y where y."dataset_id" = x."id")
    ) as j, jsonb_build_array((x."name")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."eval_datasets" x
      where coalesce(x."tenant_id"::text, '') = coalesce(page_eval_datasets.tenant::text, '')
        and (
      not (
        v_filters -> 'id' is not null
        and jsonb_typeof(v_filters -> 'id') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'id') = 'array'
          and jsonb_array_length(v_filters -> 'id') = 0
        )
      )
      or x."id" = any((case
        when jsonb_typeof(v_filters -> 'id') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'id'))
        else array[v_filters ->> 'id']
      end)::uuid[])
    )
        and (v_search is null or x."name" ilike v_search)
        and (v_after is null or (
          x."name" <= (v_after ->> 0)::text
          and (
            (x."name" < (v_after ->> 0)::text)
            or (x."name" = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."name" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'name', x."name", 'description', x."description", 'created_at', x."created_at") || jsonb_build_object(
      'item_count', (select count(*) from "better_supabase"."eval_items" i where i."dataset_id" = x."id"),
      'run_count', (select count(*) from "better_supabase"."eval_runs" y where y."dataset_id" = x."id"),
      'last_run_at', (select max(y."created_at") from "better_supabase"."eval_runs" y where y."dataset_id" = x."id")
    ) as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."eval_datasets" x
      where coalesce(x."tenant_id"::text, '') = coalesce(page_eval_datasets.tenant::text, '')
        and (
      not (
        v_filters -> 'id' is not null
        and jsonb_typeof(v_filters -> 'id') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'id') = 'array'
          and jsonb_array_length(v_filters -> 'id') = 0
        )
      )
      or x."id" = any((case
        when jsonb_typeof(v_filters -> 'id') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'id'))
        else array[v_filters ->> 'id']
      end)::uuid[])
    )
        and (v_search is null or x."name" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'name', x."name", 'description', x."description", 'created_at', x."created_at") || jsonb_build_object(
      'item_count', (select count(*) from "better_supabase"."eval_items" i where i."dataset_id" = x."id"),
      'run_count', (select count(*) from "better_supabase"."eval_runs" y where y."dataset_id" = x."id"),
      'last_run_at', (select max(y."created_at") from "better_supabase"."eval_runs" y where y."dataset_id" = x."id")
    ) as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."eval_datasets" x
      where coalesce(x."tenant_id"::text, '') = coalesce(page_eval_datasets.tenant::text, '')
        and (
      not (
        v_filters -> 'id' is not null
        and jsonb_typeof(v_filters -> 'id') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'id') = 'array'
          and jsonb_array_length(v_filters -> 'id') = 0
        )
      )
      or x."id" = any((case
        when jsonb_typeof(v_filters -> 'id') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'id'))
        else array[v_filters ->> 'id']
      end)::uuid[])
    )
        and (v_search is null or x."name" ilike v_search)
        and (v_after is null or (
          x."created_at" <= (v_after ->> 0)::timestamptz
          and (
            (x."created_at" < (v_after ->> 0)::timestamptz)
            or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'lastRunAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'name', x."name", 'description', x."description", 'created_at', x."created_at") || jsonb_build_object(
      'item_count', (select count(*) from "better_supabase"."eval_items" i where i."dataset_id" = x."id"),
      'run_count', (select count(*) from "better_supabase"."eval_runs" y where y."dataset_id" = x."id"),
      'last_run_at', (select max(y."created_at") from "better_supabase"."eval_runs" y where y."dataset_id" = x."id")
    ) as j, jsonb_build_array((coalesce((select max(y."created_at") from "better_supabase"."eval_runs" y where y."dataset_id" = x."id"), 'epoch'::timestamptz))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."eval_datasets" x
      where coalesce(x."tenant_id"::text, '') = coalesce(page_eval_datasets.tenant::text, '')
        and (
      not (
        v_filters -> 'id' is not null
        and jsonb_typeof(v_filters -> 'id') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'id') = 'array'
          and jsonb_array_length(v_filters -> 'id') = 0
        )
      )
      or x."id" = any((case
        when jsonb_typeof(v_filters -> 'id') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'id'))
        else array[v_filters ->> 'id']
      end)::uuid[])
    )
        and (v_search is null or x."name" ilike v_search)
        and (v_after is null or (coalesce((select max(y."created_at") from "better_supabase"."eval_runs" y where y."dataset_id" = x."id"), 'epoch'::timestamptz), x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by coalesce((select max(y."created_at") from "better_supabase"."eval_runs" y where y."dataset_id" = x."id"), 'epoch'::timestamptz) asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'lastRunAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'name', x."name", 'description', x."description", 'created_at', x."created_at") || jsonb_build_object(
      'item_count', (select count(*) from "better_supabase"."eval_items" i where i."dataset_id" = x."id"),
      'run_count', (select count(*) from "better_supabase"."eval_runs" y where y."dataset_id" = x."id"),
      'last_run_at', (select max(y."created_at") from "better_supabase"."eval_runs" y where y."dataset_id" = x."id")
    ) as j, jsonb_build_array((coalesce((select max(y."created_at") from "better_supabase"."eval_runs" y where y."dataset_id" = x."id"), 'epoch'::timestamptz))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."eval_datasets" x
      where coalesce(x."tenant_id"::text, '') = coalesce(page_eval_datasets.tenant::text, '')
        and (
      not (
        v_filters -> 'id' is not null
        and jsonb_typeof(v_filters -> 'id') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'id') = 'array'
          and jsonb_array_length(v_filters -> 'id') = 0
        )
      )
      or x."id" = any((case
        when jsonb_typeof(v_filters -> 'id') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'id'))
        else array[v_filters ->> 'id']
      end)::uuid[])
    )
        and (v_search is null or x."name" ilike v_search)
        and (v_after is null or (
          coalesce((select max(y."created_at") from "better_supabase"."eval_runs" y where y."dataset_id" = x."id"), 'epoch'::timestamptz) <= (v_after ->> 0)::timestamptz
          and (
            (coalesce((select max(y."created_at") from "better_supabase"."eval_runs" y where y."dataset_id" = x."id"), 'epoch'::timestamptz) < (v_after ->> 0)::timestamptz)
            or (coalesce((select max(y."created_at") from "better_supabase"."eval_runs" y where y."dataset_id" = x."id"), 'epoch'::timestamptz) = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by coalesce((select max(y."created_at") from "better_supabase"."eval_runs" y where y."dataset_id" = x."id"), 'epoch'::timestamptz) desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."eval_datasets" x
      where coalesce(x."tenant_id"::text, '') = coalesce(page_eval_datasets.tenant::text, '')
        and (
      not (
        v_filters -> 'id' is not null
        and jsonb_typeof(v_filters -> 'id') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'id') = 'array'
          and jsonb_array_length(v_filters -> 'id') = 0
        )
      )
      or x."id" = any((case
        when jsonb_typeof(v_filters -> 'id') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'id'))
        else array[v_filters ->> 'id']
      end)::uuid[])
    )
        and (v_search is null or x."name" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."page_eval_datasets"(uuid, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."page_eval_datasets"(uuid, jsonb) to service_role;

-- A tenant's runs (the system's when tenant is null) as a keyset page (ADR
-- 1077), newest first. filters is { datasetId (a uuid or a list), status,
-- model, promptName (a value or a list), search (prompt name, model), sort
-- (createdAt, finishedAt), direction, facet, count, limit, after,
-- paged, total, totalCap }.
create or replace function "better_supabase"."page_eval_runs"(tenant uuid default null, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_eval_runs.filters, '{}'::jsonb);
  v_search text := case when nullif(trim(v_filters ->> 'search'), '') is null then null
    else '%' || replace(replace(replace(trim(v_filters ->> 'search'), '\', '\\'), '%', '\%'), '_', '\_') || '%' end;
  v_limit integer := least(greatest(coalesce((v_filters ->> 'limit')::integer, 50), 1), 200);
  v_after jsonb := v_filters -> 'after';
  v_paged boolean := coalesce((v_filters ->> 'paged')::boolean, false);
  v_total_cap integer := least(greatest(coalesce((v_filters ->> 'totalCap')::integer, 10000), 1), 100000);
  v_items jsonb;
  v_more boolean;
  v_next jsonb;
  v_total integer;
  v_sort text := nullif(v_filters ->> 'sort', '');
  v_dir text := nullif(v_filters ->> 'direction', '');
  v_facet text := nullif(v_filters ->> 'facet', '');
  v_count boolean := coalesce((v_filters ->> 'count')::boolean, false);
  v_result jsonb;
begin
  if exists (
      select 1
      from jsonb_array_elements_text(
        case
          when jsonb_typeof(v_filters -> 'datasetId') = 'array' then v_filters -> 'datasetId'
          when jsonb_typeof(v_filters -> 'datasetId') in ('string', 'number') then jsonb_build_array(v_filters -> 'datasetId')
          else '[]'::jsonb
        end
      ) s
      where s !~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$'
    ) then
    raise exception 'datasetId is a uuid' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('status', 'model', 'promptName') then
      raise exception 'facet is one of status, model, promptName' using errcode = '22023', hint = 'AI_EVAL_INVALID';
    end if;
    with s as (
      select (case v_facet when 'status' then (x."status")::text when 'model' then (x."model")::text when 'promptName' then (x."prompt_name")::text end) as v
      from "better_supabase"."eval_runs" x
      where coalesce(x."tenant_id"::text, '') = coalesce(page_eval_runs.tenant::text, '')
        and (
      not (
        v_filters -> 'datasetId' is not null
        and jsonb_typeof(v_filters -> 'datasetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'datasetId') = 'array'
          and jsonb_array_length(v_filters -> 'datasetId') = 0
        )
      )
      or x."dataset_id" = any((case
        when jsonb_typeof(v_filters -> 'datasetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'datasetId'))
        else array[v_filters ->> 'datasetId']
      end)::uuid[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'model' is not null
        and jsonb_typeof(v_filters -> 'model') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'model') = 'array'
          and jsonb_array_length(v_filters -> 'model') = 0
        )
      )
      or (x."model")::text = any((case
        when jsonb_typeof(v_filters -> 'model') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'model'))
        else array[v_filters ->> 'model']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'promptName' is not null
        and jsonb_typeof(v_filters -> 'promptName') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'promptName') = 'array'
          and jsonb_array_length(v_filters -> 'promptName') = 0
        )
      )
      or (x."prompt_name")::text = any((case
        when jsonb_typeof(v_filters -> 'promptName') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'promptName'))
        else array[v_filters ->> 'promptName']
      end)::text[])
    )
        and (v_search is null or x."prompt_name" ilike v_search or x."model" ilike v_search)
      limit v_total_cap + 1
    )
    select jsonb_build_object('facet', v_facet, 'values', coalesce(jsonb_agg(jsonb_build_object('value', g.v, 'count', jsonb_build_object('value', g.n, 'exact', g.exact)) order by g.n desc, g.v), '[]'::jsonb))
    into v_result
    from (
      select s.v, count(*) as n, (select count(*) from s) <= v_total_cap as exact
      from s where s.v is not null group by s.v order by n desc, s.v limit 100
    ) g;
    return v_result;
  end if;
  if v_count then
    select count(*) into v_total from (
      select 1 from "better_supabase"."eval_runs" x
      where coalesce(x."tenant_id"::text, '') = coalesce(page_eval_runs.tenant::text, '')
        and (
      not (
        v_filters -> 'datasetId' is not null
        and jsonb_typeof(v_filters -> 'datasetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'datasetId') = 'array'
          and jsonb_array_length(v_filters -> 'datasetId') = 0
        )
      )
      or x."dataset_id" = any((case
        when jsonb_typeof(v_filters -> 'datasetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'datasetId'))
        else array[v_filters ->> 'datasetId']
      end)::uuid[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'model' is not null
        and jsonb_typeof(v_filters -> 'model') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'model') = 'array'
          and jsonb_array_length(v_filters -> 'model') = 0
        )
      )
      or (x."model")::text = any((case
        when jsonb_typeof(v_filters -> 'model') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'model'))
        else array[v_filters ->> 'model']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'promptName' is not null
        and jsonb_typeof(v_filters -> 'promptName') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'promptName') = 'array'
          and jsonb_array_length(v_filters -> 'promptName') = 0
        )
      )
      or (x."prompt_name")::text = any((case
        when jsonb_typeof(v_filters -> 'promptName') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'promptName'))
        else array[v_filters ->> 'promptName']
      end)::text[])
    )
        and (v_search is null or x."prompt_name" ilike v_search or x."model" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('createdAt', 'finishedAt') then
    raise exception 'sort is one of createdAt, finishedAt' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'dataset_id', x."dataset_id", 'tenant_id', x."tenant_id", 'prompt_name', x."prompt_name", 'prompt_version', x."prompt_version", 'model', x."model", 'config', x."config", 'scorers', x."scorers", 'scorer_hash', x."scorer_hash", 'split', x."split", 'status', x."status", 'summary', x."summary", 'created_at', x."created_at", 'finished_at', x."finished_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."eval_runs" x
      where coalesce(x."tenant_id"::text, '') = coalesce(page_eval_runs.tenant::text, '')
        and (
      not (
        v_filters -> 'datasetId' is not null
        and jsonb_typeof(v_filters -> 'datasetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'datasetId') = 'array'
          and jsonb_array_length(v_filters -> 'datasetId') = 0
        )
      )
      or x."dataset_id" = any((case
        when jsonb_typeof(v_filters -> 'datasetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'datasetId'))
        else array[v_filters ->> 'datasetId']
      end)::uuid[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'model' is not null
        and jsonb_typeof(v_filters -> 'model') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'model') = 'array'
          and jsonb_array_length(v_filters -> 'model') = 0
        )
      )
      or (x."model")::text = any((case
        when jsonb_typeof(v_filters -> 'model') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'model'))
        else array[v_filters ->> 'model']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'promptName' is not null
        and jsonb_typeof(v_filters -> 'promptName') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'promptName') = 'array'
          and jsonb_array_length(v_filters -> 'promptName') = 0
        )
      )
      or (x."prompt_name")::text = any((case
        when jsonb_typeof(v_filters -> 'promptName') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'promptName'))
        else array[v_filters ->> 'promptName']
      end)::text[])
    )
        and (v_search is null or x."prompt_name" ilike v_search or x."model" ilike v_search)
        and (v_after is null or (
          x."created_at" >= (v_after ->> 0)::timestamptz
          and (
            (x."created_at" > (v_after ->> 0)::timestamptz)
            or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by x."created_at" asc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'dataset_id', x."dataset_id", 'tenant_id', x."tenant_id", 'prompt_name', x."prompt_name", 'prompt_version', x."prompt_version", 'model', x."model", 'config', x."config", 'scorers', x."scorers", 'scorer_hash', x."scorer_hash", 'split', x."split", 'status', x."status", 'summary', x."summary", 'created_at', x."created_at", 'finished_at', x."finished_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."eval_runs" x
      where coalesce(x."tenant_id"::text, '') = coalesce(page_eval_runs.tenant::text, '')
        and (
      not (
        v_filters -> 'datasetId' is not null
        and jsonb_typeof(v_filters -> 'datasetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'datasetId') = 'array'
          and jsonb_array_length(v_filters -> 'datasetId') = 0
        )
      )
      or x."dataset_id" = any((case
        when jsonb_typeof(v_filters -> 'datasetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'datasetId'))
        else array[v_filters ->> 'datasetId']
      end)::uuid[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'model' is not null
        and jsonb_typeof(v_filters -> 'model') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'model') = 'array'
          and jsonb_array_length(v_filters -> 'model') = 0
        )
      )
      or (x."model")::text = any((case
        when jsonb_typeof(v_filters -> 'model') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'model'))
        else array[v_filters ->> 'model']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'promptName' is not null
        and jsonb_typeof(v_filters -> 'promptName') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'promptName') = 'array'
          and jsonb_array_length(v_filters -> 'promptName') = 0
        )
      )
      or (x."prompt_name")::text = any((case
        when jsonb_typeof(v_filters -> 'promptName') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'promptName'))
        else array[v_filters ->> 'promptName']
      end)::text[])
    )
        and (v_search is null or x."prompt_name" ilike v_search or x."model" ilike v_search)
        and (v_after is null or (x."created_at", x."id") < ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" desc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'dataset_id', x."dataset_id", 'tenant_id', x."tenant_id", 'prompt_name', x."prompt_name", 'prompt_version', x."prompt_version", 'model', x."model", 'config', x."config", 'scorers', x."scorers", 'scorer_hash', x."scorer_hash", 'split', x."split", 'status', x."status", 'summary', x."summary", 'created_at', x."created_at", 'finished_at', x."finished_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."eval_runs" x
      where coalesce(x."tenant_id"::text, '') = coalesce(page_eval_runs.tenant::text, '')
        and (
      not (
        v_filters -> 'datasetId' is not null
        and jsonb_typeof(v_filters -> 'datasetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'datasetId') = 'array'
          and jsonb_array_length(v_filters -> 'datasetId') = 0
        )
      )
      or x."dataset_id" = any((case
        when jsonb_typeof(v_filters -> 'datasetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'datasetId'))
        else array[v_filters ->> 'datasetId']
      end)::uuid[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'model' is not null
        and jsonb_typeof(v_filters -> 'model') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'model') = 'array'
          and jsonb_array_length(v_filters -> 'model') = 0
        )
      )
      or (x."model")::text = any((case
        when jsonb_typeof(v_filters -> 'model') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'model'))
        else array[v_filters ->> 'model']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'promptName' is not null
        and jsonb_typeof(v_filters -> 'promptName') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'promptName') = 'array'
          and jsonb_array_length(v_filters -> 'promptName') = 0
        )
      )
      or (x."prompt_name")::text = any((case
        when jsonb_typeof(v_filters -> 'promptName') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'promptName'))
        else array[v_filters ->> 'promptName']
      end)::text[])
    )
        and (v_search is null or x."prompt_name" ilike v_search or x."model" ilike v_search)
        and (v_after is null or (
          x."created_at" >= (v_after ->> 0)::timestamptz
          and (
            (x."created_at" > (v_after ->> 0)::timestamptz)
            or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by x."created_at" asc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'dataset_id', x."dataset_id", 'tenant_id', x."tenant_id", 'prompt_name', x."prompt_name", 'prompt_version', x."prompt_version", 'model', x."model", 'config', x."config", 'scorers', x."scorers", 'scorer_hash', x."scorer_hash", 'split', x."split", 'status', x."status", 'summary', x."summary", 'created_at', x."created_at", 'finished_at', x."finished_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."eval_runs" x
      where coalesce(x."tenant_id"::text, '') = coalesce(page_eval_runs.tenant::text, '')
        and (
      not (
        v_filters -> 'datasetId' is not null
        and jsonb_typeof(v_filters -> 'datasetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'datasetId') = 'array'
          and jsonb_array_length(v_filters -> 'datasetId') = 0
        )
      )
      or x."dataset_id" = any((case
        when jsonb_typeof(v_filters -> 'datasetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'datasetId'))
        else array[v_filters ->> 'datasetId']
      end)::uuid[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'model' is not null
        and jsonb_typeof(v_filters -> 'model') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'model') = 'array'
          and jsonb_array_length(v_filters -> 'model') = 0
        )
      )
      or (x."model")::text = any((case
        when jsonb_typeof(v_filters -> 'model') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'model'))
        else array[v_filters ->> 'model']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'promptName' is not null
        and jsonb_typeof(v_filters -> 'promptName') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'promptName') = 'array'
          and jsonb_array_length(v_filters -> 'promptName') = 0
        )
      )
      or (x."prompt_name")::text = any((case
        when jsonb_typeof(v_filters -> 'promptName') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'promptName'))
        else array[v_filters ->> 'promptName']
      end)::text[])
    )
        and (v_search is null or x."prompt_name" ilike v_search or x."model" ilike v_search)
        and (v_after is null or (x."created_at", x."id") < ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" desc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'finishedAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'dataset_id', x."dataset_id", 'tenant_id', x."tenant_id", 'prompt_name', x."prompt_name", 'prompt_version', x."prompt_version", 'model', x."model", 'config', x."config", 'scorers', x."scorers", 'scorer_hash', x."scorer_hash", 'split', x."split", 'status', x."status", 'summary', x."summary", 'created_at', x."created_at", 'finished_at', x."finished_at") as j, jsonb_build_array((coalesce(x."finished_at", 'epoch'::timestamptz))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."eval_runs" x
      where coalesce(x."tenant_id"::text, '') = coalesce(page_eval_runs.tenant::text, '')
        and (
      not (
        v_filters -> 'datasetId' is not null
        and jsonb_typeof(v_filters -> 'datasetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'datasetId') = 'array'
          and jsonb_array_length(v_filters -> 'datasetId') = 0
        )
      )
      or x."dataset_id" = any((case
        when jsonb_typeof(v_filters -> 'datasetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'datasetId'))
        else array[v_filters ->> 'datasetId']
      end)::uuid[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'model' is not null
        and jsonb_typeof(v_filters -> 'model') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'model') = 'array'
          and jsonb_array_length(v_filters -> 'model') = 0
        )
      )
      or (x."model")::text = any((case
        when jsonb_typeof(v_filters -> 'model') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'model'))
        else array[v_filters ->> 'model']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'promptName' is not null
        and jsonb_typeof(v_filters -> 'promptName') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'promptName') = 'array'
          and jsonb_array_length(v_filters -> 'promptName') = 0
        )
      )
      or (x."prompt_name")::text = any((case
        when jsonb_typeof(v_filters -> 'promptName') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'promptName'))
        else array[v_filters ->> 'promptName']
      end)::text[])
    )
        and (v_search is null or x."prompt_name" ilike v_search or x."model" ilike v_search)
        and (v_after is null or (
          coalesce(x."finished_at", 'epoch'::timestamptz) >= (v_after ->> 0)::timestamptz
          and (
            (coalesce(x."finished_at", 'epoch'::timestamptz) > (v_after ->> 0)::timestamptz)
            or (coalesce(x."finished_at", 'epoch'::timestamptz) = (v_after ->> 0)::timestamptz and x."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by coalesce(x."finished_at", 'epoch'::timestamptz) asc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'finishedAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'dataset_id', x."dataset_id", 'tenant_id', x."tenant_id", 'prompt_name', x."prompt_name", 'prompt_version', x."prompt_version", 'model', x."model", 'config', x."config", 'scorers', x."scorers", 'scorer_hash', x."scorer_hash", 'split', x."split", 'status', x."status", 'summary', x."summary", 'created_at', x."created_at", 'finished_at', x."finished_at") as j, jsonb_build_array((coalesce(x."finished_at", 'epoch'::timestamptz))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."eval_runs" x
      where coalesce(x."tenant_id"::text, '') = coalesce(page_eval_runs.tenant::text, '')
        and (
      not (
        v_filters -> 'datasetId' is not null
        and jsonb_typeof(v_filters -> 'datasetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'datasetId') = 'array'
          and jsonb_array_length(v_filters -> 'datasetId') = 0
        )
      )
      or x."dataset_id" = any((case
        when jsonb_typeof(v_filters -> 'datasetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'datasetId'))
        else array[v_filters ->> 'datasetId']
      end)::uuid[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'model' is not null
        and jsonb_typeof(v_filters -> 'model') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'model') = 'array'
          and jsonb_array_length(v_filters -> 'model') = 0
        )
      )
      or (x."model")::text = any((case
        when jsonb_typeof(v_filters -> 'model') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'model'))
        else array[v_filters ->> 'model']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'promptName' is not null
        and jsonb_typeof(v_filters -> 'promptName') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'promptName') = 'array'
          and jsonb_array_length(v_filters -> 'promptName') = 0
        )
      )
      or (x."prompt_name")::text = any((case
        when jsonb_typeof(v_filters -> 'promptName') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'promptName'))
        else array[v_filters ->> 'promptName']
      end)::text[])
    )
        and (v_search is null or x."prompt_name" ilike v_search or x."model" ilike v_search)
        and (v_after is null or (coalesce(x."finished_at", 'epoch'::timestamptz), x."id") < ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by coalesce(x."finished_at", 'epoch'::timestamptz) desc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."eval_runs" x
      where coalesce(x."tenant_id"::text, '') = coalesce(page_eval_runs.tenant::text, '')
        and (
      not (
        v_filters -> 'datasetId' is not null
        and jsonb_typeof(v_filters -> 'datasetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'datasetId') = 'array'
          and jsonb_array_length(v_filters -> 'datasetId') = 0
        )
      )
      or x."dataset_id" = any((case
        when jsonb_typeof(v_filters -> 'datasetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'datasetId'))
        else array[v_filters ->> 'datasetId']
      end)::uuid[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'model' is not null
        and jsonb_typeof(v_filters -> 'model') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'model') = 'array'
          and jsonb_array_length(v_filters -> 'model') = 0
        )
      )
      or (x."model")::text = any((case
        when jsonb_typeof(v_filters -> 'model') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'model'))
        else array[v_filters ->> 'model']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'promptName' is not null
        and jsonb_typeof(v_filters -> 'promptName') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'promptName') = 'array'
          and jsonb_array_length(v_filters -> 'promptName') = 0
        )
      )
      or (x."prompt_name")::text = any((case
        when jsonb_typeof(v_filters -> 'promptName') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'promptName'))
        else array[v_filters ->> 'promptName']
      end)::text[])
    )
        and (v_search is null or x."prompt_name" ilike v_search or x."model" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."page_eval_runs"(uuid, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."page_eval_runs"(uuid, jsonb) to service_role;

-- Adds items, each an object with input and optionally expected, metadata and
-- split (main or holdout). Returns the number added; a dataset holds at most 5000.
create or replace function "better_supabase"."create_eval_items"(dataset uuid, items jsonb)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_count integer;
begin
  if not exists (select 1 from "better_supabase"."eval_datasets" x where x."id" = create_eval_items.dataset) then
    raise exception 'No eval dataset %', create_eval_items.dataset using errcode = 'P0002', hint = 'AI_EVAL_DATASET_NOT_FOUND';
  end if;
  if jsonb_typeof(create_eval_items.items) is distinct from 'array' then
    raise exception 'items must be a JSON array' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  if exists (select 1 from jsonb_array_elements(create_eval_items.items) e where jsonb_typeof(e.value) <> 'object' or not (e.value ? 'input')) then
    raise exception 'every item needs an input' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  if exists (select 1 from jsonb_array_elements(create_eval_items.items) e where coalesce(e.value ->> 'split', 'main') not in ('main', 'holdout')) then
    raise exception 'split must be main or holdout' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  if (select count(*) from "better_supabase"."eval_items" x where x."dataset_id" = create_eval_items.dataset) + jsonb_array_length(create_eval_items.items) > 5000 then
    raise exception 'A dataset holds at most 5000 items' using errcode = '54000', hint = 'AI_EVAL_DATASET_FULL';
  end if;
  insert into "better_supabase"."eval_items" ("dataset_id", "input", "expected", "metadata", "split")
  select create_eval_items.dataset, e.value -> 'input', e.value -> 'expected', coalesce(e.value -> 'metadata', '{}'::jsonb), coalesce(e.value ->> 'split', 'main')
  from jsonb_array_elements(create_eval_items.items) e;
  get diagnostics v_count = row_count;
  return v_count;
end;
$$;
revoke execute on function "better_supabase"."create_eval_items"(uuid, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."create_eval_items"(uuid, jsonb) to service_role;

-- Needs the ai-chat block, which is not installed here.
create or replace function "better_supabase"."create_eval_items_from_feedback"(dataset uuid, rating integer default -1, since timestamptz default null, max_rows integer default 100)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
begin
  raise exception 'create_eval_items_from_feedback needs the ai-chat block' using errcode = '55000', hint = 'AI_EVAL_FEEDBACK_UNAVAILABLE';
end;
$$;
revoke execute on function "better_supabase"."create_eval_items_from_feedback"(uuid, integer, timestamptz, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."create_eval_items_from_feedback"(uuid, integer, timestamptz, integer) to service_role;

-- The items of a dataset in id order after the given id. With pending_run,
-- only the items of that run's split that it has no result for yet, so a job
-- can resume.
create or replace function "better_supabase"."list_eval_items"(dataset uuid, pending_run uuid default null, after uuid default null, max_rows integer default 100)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', p."id", 'dataset_id', p."dataset_id", 'input', p."input", 'expected', p."expected", 'metadata', p."metadata", 'source_chat_id', p."source_chat_id", 'source_message_id', p."source_message_id", 'split', p."split", 'created_at', p."created_at") order by p."id"), '[]'::jsonb)
    from (
      select x.* from "better_supabase"."eval_items" x
      where x."dataset_id" = list_eval_items.dataset
        and (list_eval_items.after is null or x."id" > list_eval_items.after)
        and (list_eval_items.pending_run is null or (
          x."split" = (select y."split" from "better_supabase"."eval_runs" y where y."id" = list_eval_items.pending_run)
          and not exists (
            select 1 from "better_supabase"."eval_results" y where y."run_id" = list_eval_items.pending_run and y."item_id" = x."id"
          )
        ))
      order by x."id"
      limit least(greatest(coalesce(list_eval_items.max_rows, 100), 1), 1000)
    ) p
  );
end;
$$;
revoke execute on function "better_supabase"."list_eval_items"(uuid, uuid, uuid, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."list_eval_items"(uuid, uuid, uuid, integer) to service_role;

-- Starts a run of a dataset against one prompt version and model. config
-- holds what else decides the output (provider, temperature, topP,
-- maxOutputTokens, seed), so a compare can tell runs apart. scorers describes
-- the scorers the run uses and is kept with it, with a hash compare checks. An
-- llm_judge scorer needs a judgeModel other than the model under test, since a
-- model never grades itself. split is the part of the dataset the run covers.
-- calibration refuses an llm_judge scorer whose latest calibration is below its
-- minAgreementBps or has fewer labels than its minItems (20 without one).

create or replace function "better_supabase"."create_eval_run"(dataset uuid, prompt_name text, prompt_version integer, model text, scorers jsonb default '[]'::jsonb, config jsonb default '{}'::jsonb, split text default 'main', calibration jsonb default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_dataset "better_supabase"."eval_datasets"%rowtype;
  v_row "better_supabase"."eval_runs"%rowtype;
  v_scorers jsonb := coalesce(create_eval_run.scorers, '[]'::jsonb);
  v_config jsonb := coalesce(create_eval_run.config, '{}'::jsonb);
begin
  select x.* into v_dataset from "better_supabase"."eval_datasets" x where x."id" = create_eval_run.dataset;
  if not found then
    raise exception 'No eval dataset %', create_eval_run.dataset using errcode = 'P0002', hint = 'AI_EVAL_DATASET_NOT_FOUND';
  end if;
  if jsonb_typeof(v_scorers) <> 'array' or jsonb_typeof(v_config) <> 'object' then
    raise exception 'scorers must be a JSON array and config a JSON object' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  if exists (
    select 1 from jsonb_array_elements(v_scorers) e
    where e.value ->> 'kind' = 'llm_judge' and coalesce(e.value ->> 'judgeModel', '') = ''
  ) then
    raise exception 'An llm_judge scorer needs a judgeModel' using errcode = '22023', hint = 'AI_EVAL_JUDGE_INVALID';
  end if;
  if exists (
    select 1 from jsonb_array_elements(v_scorers) e
    where e.value ->> 'kind' = 'llm_judge' and e.value ->> 'judgeModel' = create_eval_run.model
  ) then
    raise exception 'The judge model % is the model under test', create_eval_run.model using errcode = '22023', hint = 'AI_EVAL_JUDGE_INVALID';
  end if;
  if coalesce(create_eval_run.split, 'main') not in ('main', 'holdout') then
    raise exception 'split must be main or holdout' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  if create_eval_run.calibration is not null then
    if jsonb_typeof(create_eval_run.calibration) <> 'object' or jsonb_typeof(create_eval_run.calibration -> 'minAgreementBps') is distinct from 'number' then
      raise exception 'calibration needs a minAgreementBps' using errcode = '22023', hint = 'AI_EVAL_INVALID';
    end if;
    if exists (
      select 1 from jsonb_array_elements(v_scorers) e
      where e.value ->> 'kind' = 'llm_judge' and not exists (
        select 1 from (
          select k."agreement_bps" as agreement, k."items" as labelled
          from "better_supabase"."eval_calibrations" k
          where k."scorer_hash" = encode(extensions.digest(e.value::text, 'sha256'), 'hex')
            and (k."tenant_id" is null or k."tenant_id" = v_dataset."tenant_id")
          order by k."created_at" desc limit 1
        ) latest
        where latest.agreement >= (create_eval_run.calibration ->> 'minAgreementBps')::numeric
          and latest.labelled >= coalesce((create_eval_run.calibration ->> 'minItems')::numeric, 20)
      )
    ) then
      raise exception 'An llm_judge scorer has no calibration that meets the requirement' using errcode = '22023', hint = 'AI_EVAL_JUDGE_UNCALIBRATED';
    end if;
  end if;
  insert into "better_supabase"."eval_runs" ("dataset_id", "tenant_id", "prompt_name", "prompt_version", "model", "config", "scorers", "scorer_hash", "split")
  values (create_eval_run.dataset, v_dataset."tenant_id", create_eval_run.prompt_name, create_eval_run.prompt_version, create_eval_run.model, v_config, v_scorers, encode(extensions.digest(v_scorers::text, 'sha256'), 'hex'), coalesce(create_eval_run.split, 'main'))
  returning * into v_row;
  return jsonb_build_object('id', v_row."id", 'dataset_id', v_row."dataset_id", 'tenant_id', v_row."tenant_id", 'prompt_name', v_row."prompt_name", 'prompt_version', v_row."prompt_version", 'model', v_row."model", 'config', v_row."config", 'scorers', v_row."scorers", 'scorer_hash', v_row."scorer_hash", 'split', v_row."split", 'status', v_row."status", 'summary', v_row."summary", 'created_at', v_row."created_at", 'finished_at', v_row."finished_at");
end;
$$;
revoke execute on function "better_supabase"."create_eval_run"(uuid, text, integer, text, jsonb, jsonb, text, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."create_eval_run"(uuid, text, integer, text, jsonb, jsonb, text, jsonb) to service_role;

-- Stores the output and scores of one item in a running run, replacing an
-- earlier result so a retried job is safe. scores maps a scorer name to
-- { score, passed, reason }; the result passes when there is no error and
-- every scorer passed.
create or replace function "better_supabase"."record_eval_result"(run uuid, item uuid, output text default null, scores jsonb default '{}'::jsonb, error text default null, latency_ms integer default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_run "better_supabase"."eval_runs"%rowtype;
  v_row "better_supabase"."eval_results"%rowtype;
  v_scores jsonb := coalesce(record_eval_result.scores, '{}'::jsonb);
begin
  select x.* into v_run from "better_supabase"."eval_runs" x where x."id" = record_eval_result.run;
  if not found then
    raise exception 'No eval run %', record_eval_result.run using errcode = 'P0002', hint = 'AI_EVAL_RUN_NOT_FOUND';
  end if;
  if v_run."status" <> 'running' then
    raise exception 'Eval run % is closed', record_eval_result.run using errcode = '55000', hint = 'AI_EVAL_RUN_CLOSED';
  end if;
  if not exists (select 1 from "better_supabase"."eval_items" x where x."id" = record_eval_result.item and x."dataset_id" = v_run."dataset_id") then
    raise exception 'No eval item %', record_eval_result.item using errcode = 'P0002', hint = 'AI_EVAL_ITEM_NOT_FOUND';
  end if;
  if jsonb_typeof(v_scores) <> 'object' then
    raise exception 'scores must be a JSON object' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  insert into "better_supabase"."eval_results" ("run_id", "item_id", "output", "scores", "passed", "error", "latency_ms")
  values (record_eval_result.run, record_eval_result.item, record_eval_result.output, v_scores,
    record_eval_result.error is null and not exists (select 1 from jsonb_each(v_scores) e where (e.value ->> 'passed') is distinct from 'true'),
    record_eval_result.error, record_eval_result.latency_ms)
  on conflict ("run_id", "item_id") do update set
    "output" = excluded."output", "scores" = excluded."scores", "passed" = excluded."passed",
    "error" = excluded."error", "latency_ms" = excluded."latency_ms", "created_at" = now()
  returning * into v_row;
  return jsonb_build_object('run_id', v_row."run_id", 'item_id', v_row."item_id", 'output', v_row."output", 'scores', v_row."scores", 'passed', v_row."passed", 'error', v_row."error", 'latency_ms', v_row."latency_ms", 'created_at', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."record_eval_result"(uuid, uuid, text, jsonb, text, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."record_eval_result"(uuid, uuid, text, jsonb, text, integer) to service_role;

-- The totals of a run: results, passed, failed, errored, the pass rate and the
-- average score and pass rate per scorer.
create or replace function "better_supabase"."eval_run_summary"(run uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'total', count(*),
    'passed', count(*) filter (where x."passed"),
    'failed', count(*) filter (where not x."passed" and x."error" is null),
    'errored', count(*) filter (where x."error" is not null),
    'passRate', coalesce(round(avg(case when x."passed" then 1 else 0 end), 4), 0),
    'scorers', coalesce((
      select jsonb_object_agg(t.name, jsonb_build_object('avg', t.mean, 'passRate', t.rate))
      from (
        select e.key as name, round(avg((e.value ->> 'score')::numeric), 4) as mean,
          round(avg(case when (e.value ->> 'passed') = 'true' then 1 else 0 end), 4) as rate
        from "better_supabase"."eval_results" y, jsonb_each(y."scores") e
        where y."run_id" = eval_run_summary.run
        group by e.key
      ) t
    ), '{}'::jsonb)
  )
  from "better_supabase"."eval_results" x where x."run_id" = eval_run_summary.run;
$$;
revoke execute on function "better_supabase"."eval_run_summary"(uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."eval_run_summary"(uuid) to service_role;

-- Closes a running run (completed, failed or cancelled) and stores its summary.
create or replace function "better_supabase"."finish_eval_run"(run uuid, status text default 'completed')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."eval_runs"%rowtype;
begin
  if finish_eval_run.status not in ('completed', 'failed', 'cancelled') then
    raise exception 'status must be completed, failed or cancelled' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  update "better_supabase"."eval_runs" x set "status" = finish_eval_run.status, "summary" = "better_supabase"."eval_run_summary"(finish_eval_run.run), "finished_at" = now()
  where x."id" = finish_eval_run.run and x."status" = 'running'
  returning * into v_row;
  if not found then
    select x.* into v_row from "better_supabase"."eval_runs" x where x."id" = finish_eval_run.run;
    if not found then
      raise exception 'No eval run %', finish_eval_run.run using errcode = 'P0002', hint = 'AI_EVAL_RUN_NOT_FOUND';
    end if;
  end if;
  return jsonb_build_object('id', v_row."id", 'dataset_id', v_row."dataset_id", 'tenant_id', v_row."tenant_id", 'prompt_name', v_row."prompt_name", 'prompt_version', v_row."prompt_version", 'model', v_row."model", 'config', v_row."config", 'scorers', v_row."scorers", 'scorer_hash', v_row."scorer_hash", 'split', v_row."split", 'status', v_row."status", 'summary', v_row."summary", 'created_at', v_row."created_at", 'finished_at', v_row."finished_at");
end;
$$;
revoke execute on function "better_supabase"."finish_eval_run"(uuid, text) from public, anon, authenticated;
grant execute on function "better_supabase"."finish_eval_run"(uuid, text) to service_role;

create or replace function "better_supabase"."get_eval_run"(run uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."eval_runs"%rowtype;
begin
  select x.* into v_row from "better_supabase"."eval_runs" x where x."id" = get_eval_run.run;
  if not found then
    return null;
  end if;
  return jsonb_build_object('id', v_row."id", 'dataset_id', v_row."dataset_id", 'tenant_id', v_row."tenant_id", 'prompt_name', v_row."prompt_name", 'prompt_version', v_row."prompt_version", 'model', v_row."model", 'config', v_row."config", 'scorers', v_row."scorers", 'scorer_hash', v_row."scorer_hash", 'split', v_row."split", 'status', v_row."status", 'summary', v_row."summary", 'created_at', v_row."created_at", 'finished_at', v_row."finished_at");
end;
$$;
revoke execute on function "better_supabase"."get_eval_run"(uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."get_eval_run"(uuid) to service_role;

-- The runs of a dataset, newest first.
create or replace function "better_supabase"."list_eval_runs"(dataset uuid, max_rows integer default 50)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', p."id", 'dataset_id', p."dataset_id", 'tenant_id', p."tenant_id", 'prompt_name', p."prompt_name", 'prompt_version', p."prompt_version", 'model', p."model", 'config', p."config", 'scorers', p."scorers", 'scorer_hash', p."scorer_hash", 'split', p."split", 'status', p."status", 'summary', p."summary", 'created_at', p."created_at", 'finished_at', p."finished_at") order by p."created_at" desc), '[]'::jsonb)
    from (
      select x.* from "better_supabase"."eval_runs" x where x."dataset_id" = list_eval_runs.dataset
      order by x."created_at" desc limit least(greatest(coalesce(list_eval_runs.max_rows, 100), 1), 1000)
    ) p
  );
end;
$$;
revoke execute on function "better_supabase"."list_eval_runs"(uuid, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."list_eval_runs"(uuid, integer) to service_role;

-- The results of a run in item order after the given item, optionally only
-- the ones that did not pass.
create or replace function "better_supabase"."list_eval_results"(run uuid, only_failed boolean default false, after uuid default null, max_rows integer default 100)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  return (
    select coalesce(jsonb_agg(jsonb_build_object('run_id', p."run_id", 'item_id', p."item_id", 'output', p."output", 'scores', p."scores", 'passed', p."passed", 'error', p."error", 'latency_ms', p."latency_ms", 'created_at', p."created_at") order by p."item_id"), '[]'::jsonb)
    from (
      select x.* from "better_supabase"."eval_results" x
      where x."run_id" = list_eval_results.run
        and (not coalesce(list_eval_results.only_failed, false) or not x."passed")
        and (list_eval_results.after is null or x."item_id" > list_eval_results.after)
      order by x."item_id" limit least(greatest(coalesce(list_eval_results.max_rows, 100), 1), 1000)
    ) p
  );
end;
$$;
revoke execute on function "better_supabase"."list_eval_results"(uuid, boolean, uuid, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."list_eval_results"(uuid, boolean, uuid, integer) to service_role;

-- Compares two runs of the same dataset. An item regressed when the base run
-- passed it and the candidate did not, or, with score_drop, when its average
-- score fell by more than that. It improved on the reverse. Items only one run
-- has a result for count as missing. Runs compare only under the same sampling
-- (temperature, topP, maxOutputTokens, seed), split and scorers: a
-- difference is refused unless allow_mismatch is true, and mismatches names
-- each one either way. The model and provider may differ, since that is what
-- a compare usually tests.

create or replace function "better_supabase"."compare_eval_runs"(base uuid, candidate uuid, score_drop numeric default null, allow_mismatch boolean default false)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_base "better_supabase"."eval_runs"%rowtype;
  v_candidate "better_supabase"."eval_runs"%rowtype;
  v_base_summary jsonb;
  v_candidate_summary jsonb;
  v_mismatches jsonb;
begin
  select x.* into v_base from "better_supabase"."eval_runs" x where x."id" = compare_eval_runs.base;
  if not found then
    raise exception 'No eval run %', compare_eval_runs.base using errcode = 'P0002', hint = 'AI_EVAL_RUN_NOT_FOUND';
  end if;
  select x.* into v_candidate from "better_supabase"."eval_runs" x where x."id" = compare_eval_runs.candidate;
  if not found then
    raise exception 'No eval run %', compare_eval_runs.candidate using errcode = 'P0002', hint = 'AI_EVAL_RUN_NOT_FOUND';
  end if;
  if v_base."dataset_id" <> v_candidate."dataset_id" then
    raise exception 'Runs belong to different datasets' using errcode = '22023', hint = 'AI_EVAL_RUN_MISMATCH';
  end if;
  select coalesce(jsonb_agg(k.key order by k.key), '[]'::jsonb) into v_mismatches
  from (
    select c.key from unnest(array['temperature', 'topP', 'maxOutputTokens', 'seed']) as c(key)
    where v_base."config" -> c.key is distinct from v_candidate."config" -> c.key
    union all
    select 'split' where v_base."split" <> v_candidate."split"
    union all
    select 'scorers'
    where coalesce(v_base."scorer_hash", encode(extensions.digest(v_base."scorers"::text, 'sha256'), 'hex'))
      is distinct from coalesce(v_candidate."scorer_hash", encode(extensions.digest(v_candidate."scorers"::text, 'sha256'), 'hex'))
  ) k;
  if jsonb_array_length(v_mismatches) > 0 and not coalesce(compare_eval_runs.allow_mismatch, false) then
    raise exception 'The runs differ in %; pass allow_mismatch to compare them anyway', v_mismatches::text using errcode = '22023', hint = 'AI_EVAL_RUN_MISMATCH';
  end if;
  v_base_summary := "better_supabase"."eval_run_summary"(compare_eval_runs.base);
  v_candidate_summary := "better_supabase"."eval_run_summary"(compare_eval_runs.candidate);
  return (
    with joined as materialized (
      select coalesce(b."item_id", c."item_id") as item,
        b."passed" as base_passed, c."passed" as candidate_passed,
        (select avg((e.value ->> 'score')::numeric) from jsonb_each(b."scores") e) as base_score, (select avg((e.value ->> 'score')::numeric) from jsonb_each(c."scores") e) as candidate_score,
        b."output" as base_output, c."output" as candidate_output
      from (select * from "better_supabase"."eval_results" where "run_id" = compare_eval_runs.base) b
      full join (select * from "better_supabase"."eval_results" where "run_id" = compare_eval_runs.candidate) c on c."item_id" = b."item_id"
    ), tagged as (
      select j.*, case
        when j.base_passed is null or j.candidate_passed is null then 'missing'
        when j.base_passed and not j.candidate_passed then 'regression'
        when not j.base_passed and j.candidate_passed then 'improvement'
        when compare_eval_runs.score_drop is not null and j.base_score - j.candidate_score > compare_eval_runs.score_drop then 'regression'
        when compare_eval_runs.score_drop is not null and j.candidate_score - j.base_score > compare_eval_runs.score_drop then 'improvement'
        else 'unchanged' end as kind
      from joined j
    )
    select jsonb_build_object(
      'base', v_base_summary,
      'candidate', v_candidate_summary,
      'mismatches', v_mismatches,
      'pass_rate_delta', round(coalesce((v_candidate_summary ->> 'passRate')::numeric, 0) - coalesce((v_base_summary ->> 'passRate')::numeric, 0), 4),
      'regressions', coalesce(jsonb_agg(jsonb_build_object('item_id', t.item, 'base_score', t.base_score, 'candidate_score', t.candidate_score, 'base_output', t.base_output, 'candidate_output', t.candidate_output) order by t.item) filter (where t.kind = 'regression'), '[]'::jsonb),
      'improvements', coalesce(jsonb_agg(jsonb_build_object('item_id', t.item, 'base_score', t.base_score, 'candidate_score', t.candidate_score) order by t.item) filter (where t.kind = 'improvement'), '[]'::jsonb),
      'unchanged', count(*) filter (where t.kind = 'unchanged'),
      'missing', count(*) filter (where t.kind = 'missing')
    )
    from tagged t
  );
end;
$$;
revoke execute on function "better_supabase"."compare_eval_runs"(uuid, uuid, numeric, boolean) from public, anon, authenticated;
grant execute on function "better_supabase"."compare_eval_runs"(uuid, uuid, numeric, boolean) to service_role;

-- How well a scorer agrees with people, one row per check. scorer_hash is the
-- hash of the whole scorer description, so a changed rubric, threshold or judge
-- model starts without one.
create table "better_supabase"."eval_calibrations" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid,
  "scorer" jsonb not null constraint bsb_eval_calibrations_scorer_check check (jsonb_typeof("scorer") = 'object'),
  "scorer_hash" text not null,
  "items" integer not null constraint bsb_eval_calibrations_items_check check ("items" >= 1),
  "agreed" integer not null constraint bsb_eval_calibrations_check check ("agreed" >= 0 and "agreed" <= "items"),
  "false_passes" integer not null constraint bsb_eval_calibrations_false_passes_check check ("false_passes" >= 0),
  "false_fails" integer not null constraint bsb_eval_calibrations_false_fails_check check ("false_fails" >= 0),
  "agreement_bps" integer not null constraint bsb_eval_calibrations_agreement_bps_check check ("agreement_bps" >= 0 and "agreement_bps" <= 10000),
  "created_at" timestamptz not null default now()
);
create index "eval_calibrations_scorer_idx" on "better_supabase"."eval_calibrations" ("tenant_id", "scorer_hash", "created_at" desc);
alter table "better_supabase"."eval_calibrations" enable row level security;
revoke all on "better_supabase"."eval_calibrations" from public, anon, authenticated;
grant all on "better_supabase"."eval_calibrations" to service_role;

-- A monitor scores sample_bps of the finished ai-chat runs. It keeps no prompt
-- and no answer: the run holds those, under that chat's own access and
-- retention.
create table "better_supabase"."eval_monitors" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid,
  "name" text not null constraint bsb_eval_monitors_name_check check ("name" ~ '^[a-z0-9][a-z0-9_.:/-]{0,127}$'),
  "agent_id" text,
  "sample_bps" integer not null constraint bsb_eval_monitors_sample_bps_check check ("sample_bps" >= 1 and "sample_bps" <= 10000),
  "scorers" jsonb not null constraint bsb_eval_monitors_scorers_check check (jsonb_typeof("scorers") = 'array'),
  "alert_below_bps" integer constraint bsb_eval_monitors_alert_below_bps_check check ("alert_below_bps" >= 1 and "alert_below_bps" <= 10000),
  "window_size" integer not null default 100 constraint bsb_eval_monitors_window_size_check check ("window_size" >= 20 and "window_size" <= 1000),
  "enabled" boolean not null default true,
  "notified_status" text not null default 'ok' constraint bsb_eval_monitors_notified_status_check check ("notified_status" in ('ok', 'failing')),
  "created_at" timestamptz not null default now()
);
create unique index "bsb_eval_monitors_key" on "better_supabase"."eval_monitors" ((coalesce("tenant_id"::text, '')), "name");
create index "eval_monitors_tenant_idx" on "better_supabase"."eval_monitors" ("tenant_id");
alter table "better_supabase"."eval_monitors" enable row level security;
revoke all on "better_supabase"."eval_monitors" from public, anon, authenticated;
grant all on "better_supabase"."eval_monitors" to service_role;

create table "better_supabase"."eval_monitor_scores" (
  "monitor_id" uuid not null references "better_supabase"."eval_monitors" ("id") on delete cascade,
  "run_id" uuid not null,
  "scores" jsonb not null default '{}'::jsonb constraint bsb_eval_monitor_scores_scores_check check (jsonb_typeof("scores") = 'object'),
  "passed" boolean not null,
  "error" text,
  "created_at" timestamptz not null default now(),
  primary key ("monitor_id", "run_id")
);
create index "eval_monitor_scores_recent_idx" on "better_supabase"."eval_monitor_scores" ("monitor_id", "created_at" desc);
alter table "better_supabase"."eval_monitor_scores" enable row level security;
revoke all on "better_supabase"."eval_monitor_scores" from public, anon, authenticated;
grant all on "better_supabase"."eval_monitor_scores" to service_role;

-- Stores how a scorer did against human labels. labels is an array of objects
-- with expected (the person's verdict) and actual (the scorer's).
create or replace function "better_supabase"."record_eval_calibration"(scorer jsonb, labels jsonb, tenant uuid default null)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."eval_calibrations"%rowtype;
  v_items integer;
  v_false_passes integer;
  v_false_fails integer;
begin
  if jsonb_typeof(record_eval_calibration.scorer) is distinct from 'object' or jsonb_typeof(record_eval_calibration.labels) is distinct from 'array' then
    raise exception 'scorer must be a JSON object and labels a JSON array' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  if exists (
    select 1 from jsonb_array_elements(record_eval_calibration.labels) e
    where jsonb_typeof(e.value -> 'expected') is distinct from 'boolean' or jsonb_typeof(e.value -> 'actual') is distinct from 'boolean'
  ) or jsonb_array_length(record_eval_calibration.labels) = 0 then
    raise exception 'every label needs an expected and an actual verdict' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  select count(*),
    count(*) filter (where e.value -> 'actual' = 'true'::jsonb and e.value -> 'expected' = 'false'::jsonb),
    count(*) filter (where e.value -> 'actual' = 'false'::jsonb and e.value -> 'expected' = 'true'::jsonb)
  into v_items, v_false_passes, v_false_fails
  from jsonb_array_elements(record_eval_calibration.labels) e;
  insert into "better_supabase"."eval_calibrations" ("tenant_id", "scorer", "scorer_hash", "items", "agreed", "false_passes", "false_fails", "agreement_bps")
  values (record_eval_calibration.tenant, record_eval_calibration.scorer, encode(extensions.digest(record_eval_calibration.scorer::text, 'sha256'), 'hex'),
    v_items, v_items - v_false_passes - v_false_fails, v_false_passes, v_false_fails,
    floor((v_items - v_false_passes - v_false_fails) * 10000.0 / v_items)::integer)
  returning * into v_row;
  return jsonb_build_object('id', v_row."id", 'tenant_id', v_row."tenant_id", 'scorer', v_row."scorer", 'scorer_hash', v_row."scorer_hash", 'items', v_row."items", 'agreed', v_row."agreed", 'false_passes', v_row."false_passes", 'false_fails', v_row."false_fails", 'agreement_bps', v_row."agreement_bps", 'created_at', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."record_eval_calibration"(jsonb, jsonb, uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."record_eval_calibration"(jsonb, jsonb, uuid) to service_role;

-- The latest calibration of exactly this scorer that a tenant may use: its own
-- or the system's. Null when there is none.
create or replace function "better_supabase"."get_eval_calibration"(scorer jsonb, tenant uuid default null)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."eval_calibrations"%rowtype;
begin
  select x.* into v_row from "better_supabase"."eval_calibrations" x
  where x."scorer_hash" = encode(extensions.digest(get_eval_calibration.scorer::text, 'sha256'), 'hex')
    and (x."tenant_id" is null or x."tenant_id" = get_eval_calibration.tenant)
  order by x."created_at" desc limit 1;
  if not found then
    return null;
  end if;
  return jsonb_build_object('id', v_row."id", 'tenant_id', v_row."tenant_id", 'scorer', v_row."scorer", 'scorer_hash', v_row."scorer_hash", 'items', v_row."items", 'agreed', v_row."agreed", 'false_passes', v_row."false_passes", 'false_fails', v_row."false_fails", 'agreement_bps', v_row."agreement_bps", 'created_at', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."get_eval_calibration"(jsonb, uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."get_eval_calibration"(jsonb, uuid) to service_role;

-- Creates a monitor for a tenant's runs (every tenant's without one), or
-- changes the one with that name. A new threshold or scorer keeps its scores.
create or replace function "better_supabase"."upsert_eval_monitor"(name text, sample_bps integer, scorers jsonb, tenant uuid default null, agent text default null, alert_below_bps integer default null, window_size integer default 100, enabled boolean default true, calibration jsonb default null)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."eval_monitors"%rowtype;
begin
  if jsonb_typeof(upsert_eval_monitor.scorers) is distinct from 'array' or jsonb_array_length(upsert_eval_monitor.scorers) = 0 then
    raise exception 'scorers must be a JSON array with a scorer' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  if exists (
    select 1 from jsonb_array_elements(upsert_eval_monitor.scorers) e
    where e.value ->> 'kind' = 'llm_judge' and coalesce(e.value ->> 'judgeModel', '') = ''
  ) then
    raise exception 'An llm_judge scorer needs a judgeModel' using errcode = '22023', hint = 'AI_EVAL_JUDGE_INVALID';
  end if;
  if upsert_eval_monitor.calibration is not null then
    if jsonb_typeof(upsert_eval_monitor.calibration) <> 'object' or jsonb_typeof(upsert_eval_monitor.calibration -> 'minAgreementBps') is distinct from 'number' then
      raise exception 'calibration needs a minAgreementBps' using errcode = '22023', hint = 'AI_EVAL_INVALID';
    end if;
    if exists (
      select 1 from jsonb_array_elements(upsert_eval_monitor.scorers) e
      where e.value ->> 'kind' = 'llm_judge' and not exists (
        select 1 from (
          select k."agreement_bps" as agreement, k."items" as labelled
          from "better_supabase"."eval_calibrations" k
          where k."scorer_hash" = encode(extensions.digest(e.value::text, 'sha256'), 'hex')
            and (k."tenant_id" is null or k."tenant_id" = upsert_eval_monitor.tenant)
          order by k."created_at" desc limit 1
        ) latest
        where latest.agreement >= (upsert_eval_monitor.calibration ->> 'minAgreementBps')::numeric
          and latest.labelled >= coalesce((upsert_eval_monitor.calibration ->> 'minItems')::numeric, 20)
      )
    ) then
      raise exception 'An llm_judge scorer has no calibration that meets the requirement' using errcode = '22023', hint = 'AI_EVAL_JUDGE_UNCALIBRATED';
    end if;
  end if;
  insert into "better_supabase"."eval_monitors" ("tenant_id", "name", "agent_id", "sample_bps", "scorers", "alert_below_bps", "window_size", "enabled")
  values (upsert_eval_monitor.tenant, upsert_eval_monitor.name, upsert_eval_monitor.agent, upsert_eval_monitor.sample_bps, upsert_eval_monitor.scorers, upsert_eval_monitor.alert_below_bps, coalesce(upsert_eval_monitor.window_size, 100), coalesce(upsert_eval_monitor.enabled, true))
  on conflict ((coalesce("tenant_id"::text, '')), "name") do update set
    "agent_id" = excluded."agent_id", "sample_bps" = excluded."sample_bps", "scorers" = excluded."scorers",
    "alert_below_bps" = excluded."alert_below_bps", "window_size" = excluded."window_size", "enabled" = excluded."enabled"
  returning * into v_row;
  return jsonb_build_object('id', v_row."id", 'tenant_id', v_row."tenant_id", 'name', v_row."name", 'agent_id', v_row."agent_id", 'sample_bps', v_row."sample_bps", 'scorers', v_row."scorers", 'alert_below_bps', v_row."alert_below_bps", 'window_size', v_row."window_size", 'enabled', v_row."enabled", 'notified_status', v_row."notified_status", 'created_at', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."upsert_eval_monitor"(text, integer, jsonb, uuid, text, integer, integer, boolean, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."upsert_eval_monitor"(text, integer, jsonb, uuid, text, integer, integer, boolean, jsonb) to service_role;

create or replace function "better_supabase"."get_eval_monitor"(monitor uuid)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."eval_monitors"%rowtype;
begin
  select x.* into v_row from "better_supabase"."eval_monitors" x where x."id" = get_eval_monitor.monitor;
  if not found then
    return null;
  end if;
  return jsonb_build_object('id', v_row."id", 'tenant_id', v_row."tenant_id", 'name', v_row."name", 'agent_id', v_row."agent_id", 'sample_bps', v_row."sample_bps", 'scorers', v_row."scorers", 'alert_below_bps', v_row."alert_below_bps", 'window_size', v_row."window_size", 'enabled', v_row."enabled", 'notified_status', v_row."notified_status", 'created_at', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."get_eval_monitor"(uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."get_eval_monitor"(uuid) to service_role;

-- A tenant's monitors (the system's without one), by name.
create or replace function "better_supabase"."list_eval_monitors"(tenant uuid default null, max_rows integer default 200)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_column
begin
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', p."id", 'tenant_id', p."tenant_id", 'name', p."name", 'agent_id', p."agent_id", 'sample_bps', p."sample_bps", 'scorers', p."scorers", 'alert_below_bps', p."alert_below_bps", 'window_size', p."window_size", 'enabled', p."enabled", 'notified_status', p."notified_status", 'created_at', p."created_at") order by p."name", p."id"), '[]'::jsonb)
    from (
      select x.* from "better_supabase"."eval_monitors" x
      where coalesce(x."tenant_id"::text, '') = coalesce(list_eval_monitors.tenant::text, '')
      order by x."name", x."id"
      limit least(greatest(coalesce(list_eval_monitors.max_rows, 200), 1), 1000)
    ) p
  );
end;
$$;
revoke execute on function "better_supabase"."list_eval_monitors"(uuid, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."list_eval_monitors"(uuid, integer) to service_role;

-- Needs the ai-chat block with the parent of each message.
create or replace function "better_supabase"."list_eval_monitor_samples"(monitor uuid, max_rows integer default 50)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
begin
  raise exception 'list_eval_monitor_samples needs the ai-chat block' using errcode = '55000', hint = 'AI_EVAL_MONITOR_UNAVAILABLE';
end;
$$;
revoke execute on function "better_supabase"."list_eval_monitor_samples"(uuid, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."list_eval_monitor_samples"(uuid, integer) to service_role;

-- Stores the scores of one run. A retry replaces them. The run passes when
-- there is no error and every scorer passed.
create or replace function "better_supabase"."record_eval_monitor_score"(monitor uuid, run uuid, scores jsonb default '{}'::jsonb, error text default null)
returns void
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_scores jsonb := coalesce(record_eval_monitor_score.scores, '{}'::jsonb);
begin
  if not exists (select 1 from "better_supabase"."eval_monitors" x where x."id" = record_eval_monitor_score.monitor) then
    raise exception 'No eval monitor %', record_eval_monitor_score.monitor using errcode = 'P0002', hint = 'AI_EVAL_MONITOR_NOT_FOUND';
  end if;
  if jsonb_typeof(v_scores) <> 'object' then
    raise exception 'scores must be a JSON object' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  insert into "better_supabase"."eval_monitor_scores" ("monitor_id", "run_id", "scores", "passed", "error")
  values (record_eval_monitor_score.monitor, record_eval_monitor_score.run, v_scores,
    record_eval_monitor_score.error is null and not exists (select 1 from jsonb_each(v_scores) e where (e.value ->> 'passed') is distinct from 'true'),
    record_eval_monitor_score.error)
  on conflict ("monitor_id", "run_id") do update set
    "scores" = excluded."scores", "passed" = excluded."passed", "error" = excluded."error";
end;
$$;
revoke execute on function "better_supabase"."record_eval_monitor_score"(uuid, uuid, jsonb, text) from public, anon, authenticated;
grant execute on function "better_supabase"."record_eval_monitor_score"(uuid, uuid, jsonb, text) to service_role;

-- The pass rate over a monitor's latest window_size scored runs. A run whose
-- scoring failed counts as errored and not toward the rate. status is pending
-- below 20 scores, failing under alert_below_bps and ok otherwise.
create or replace function "better_supabase"."get_eval_monitor_health"(monitor uuid)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_monitor "better_supabase"."eval_monitors"%rowtype;
  v_scored integer;
  v_passed integer;
  v_errored integer;
  v_rate integer;
begin
  select x.* into v_monitor from "better_supabase"."eval_monitors" x where x."id" = get_eval_monitor_health.monitor;
  if not found then
    raise exception 'No eval monitor %', get_eval_monitor_health.monitor using errcode = 'P0002', hint = 'AI_EVAL_MONITOR_NOT_FOUND';
  end if;
  select count(*) filter (where w."error" is null), count(*) filter (where w."passed"), count(*) filter (where w."error" is not null)
  into v_scored, v_passed, v_errored
  from (
    select x.* from "better_supabase"."eval_monitor_scores" x where x."monitor_id" = v_monitor."id"
    order by x."created_at" desc limit v_monitor."window_size"
  ) w;
  v_rate := case when v_scored > 0 then floor(v_passed * 10000.0 / v_scored)::integer end;
  return jsonb_build_object(
    'scored', v_scored,
    'passed', v_passed,
    'errored', v_errored,
    'pass_rate_bps', v_rate,
    'status', case
      when v_scored < 20 then 'pending'
      when v_monitor."alert_below_bps" is not null and v_rate < v_monitor."alert_below_bps" then 'failing'
      else 'ok' end,
    'notified_status', v_monitor."notified_status"
  );
end;
$$;
revoke execute on function "better_supabase"."get_eval_monitor_health"(uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."get_eval_monitor_health"(uuid) to service_role;

-- Records that people were told about a monitor's status, so a job that was
-- stopped before it could tell them tries again.
create or replace function "better_supabase"."acknowledge_eval_monitor_status"(monitor uuid, status text)
returns void
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
begin
  if acknowledge_eval_monitor_status.status not in ('ok', 'failing') then
    raise exception 'status must be ok or failing' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  update "better_supabase"."eval_monitors" x set "notified_status" = acknowledge_eval_monitor_status.status
  where x."id" = acknowledge_eval_monitor_status.monitor;
  if not found then
    raise exception 'No eval monitor %', acknowledge_eval_monitor_status.monitor using errcode = 'P0002', hint = 'AI_EVAL_MONITOR_NOT_FOUND';
  end if;
end;
$$;
revoke execute on function "better_supabase"."acknowledge_eval_monitor_status"(uuid, text) from public, anon, authenticated;
grant execute on function "better_supabase"."acknowledge_eval_monitor_status"(uuid, text) to service_role;

-- blocks.ai-evals.api: entry points for the Data API.
create schema if not exists "api";
grant usage on schema "api" to anon, authenticated, service_role;

create or replace function "api"."create_eval_dataset"(name text, tenant uuid default null, description text default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."create_eval_dataset"($1, $2, $3) $$;
revoke execute on function "api"."create_eval_dataset"(text, uuid, text) from public, anon, authenticated;
grant execute on function "api"."create_eval_dataset"(text, uuid, text) to service_role;

create or replace function "api"."get_eval_dataset"(dataset uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."get_eval_dataset"($1) $$;
revoke execute on function "api"."get_eval_dataset"(uuid) from public, anon, authenticated;
grant execute on function "api"."get_eval_dataset"(uuid) to service_role;

create or replace function "api"."list_eval_datasets"(tenant uuid default null, after text default null, max_rows integer default 50)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."list_eval_datasets"($1, $2, $3) $$;
revoke execute on function "api"."list_eval_datasets"(uuid, text, integer) from public, anon, authenticated;
grant execute on function "api"."list_eval_datasets"(uuid, text, integer) to service_role;

create or replace function "api"."page_eval_datasets"(tenant uuid default null, filters jsonb default '{}')
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."page_eval_datasets"($1, $2) $$;
revoke execute on function "api"."page_eval_datasets"(uuid, jsonb) from public, anon, authenticated;
grant execute on function "api"."page_eval_datasets"(uuid, jsonb) to service_role;

create or replace function "api"."page_eval_runs"(tenant uuid default null, filters jsonb default '{}')
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."page_eval_runs"($1, $2) $$;
revoke execute on function "api"."page_eval_runs"(uuid, jsonb) from public, anon, authenticated;
grant execute on function "api"."page_eval_runs"(uuid, jsonb) to service_role;

create or replace function "api"."create_eval_items"(dataset uuid, items jsonb)
returns integer
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."create_eval_items"($1, $2) $$;
revoke execute on function "api"."create_eval_items"(uuid, jsonb) from public, anon, authenticated;
grant execute on function "api"."create_eval_items"(uuid, jsonb) to service_role;

create or replace function "api"."create_eval_items_from_feedback"(dataset uuid, rating integer default -1, since timestamptz default null, max_rows integer default 100)
returns integer
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."create_eval_items_from_feedback"($1, $2, $3, $4) $$;
revoke execute on function "api"."create_eval_items_from_feedback"(uuid, integer, timestamptz, integer) from public, anon, authenticated;
grant execute on function "api"."create_eval_items_from_feedback"(uuid, integer, timestamptz, integer) to service_role;

create or replace function "api"."list_eval_items"(dataset uuid, pending_run uuid default null, after uuid default null, max_rows integer default 100)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."list_eval_items"($1, $2, $3, $4) $$;
revoke execute on function "api"."list_eval_items"(uuid, uuid, uuid, integer) from public, anon, authenticated;
grant execute on function "api"."list_eval_items"(uuid, uuid, uuid, integer) to service_role;

create or replace function "api"."create_eval_run"(dataset uuid, prompt_name text, prompt_version integer, model text, scorers jsonb default '[]'::jsonb, config jsonb default '{}'::jsonb, split text default 'main', calibration jsonb default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."create_eval_run"($1, $2, $3, $4, $5, $6, $7, $8) $$;
revoke execute on function "api"."create_eval_run"(uuid, text, integer, text, jsonb, jsonb, text, jsonb) from public, anon, authenticated;
grant execute on function "api"."create_eval_run"(uuid, text, integer, text, jsonb, jsonb, text, jsonb) to service_role;

create or replace function "api"."record_eval_result"(run uuid, item uuid, output text default null, scores jsonb default '{}'::jsonb, error text default null, latency_ms integer default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."record_eval_result"($1, $2, $3, $4, $5, $6) $$;
revoke execute on function "api"."record_eval_result"(uuid, uuid, text, jsonb, text, integer) from public, anon, authenticated;
grant execute on function "api"."record_eval_result"(uuid, uuid, text, jsonb, text, integer) to service_role;

create or replace function "api"."eval_run_summary"(run uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."eval_run_summary"($1) $$;
revoke execute on function "api"."eval_run_summary"(uuid) from public, anon, authenticated;
grant execute on function "api"."eval_run_summary"(uuid) to service_role;

create or replace function "api"."finish_eval_run"(run uuid, status text default 'completed')
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."finish_eval_run"($1, $2) $$;
revoke execute on function "api"."finish_eval_run"(uuid, text) from public, anon, authenticated;
grant execute on function "api"."finish_eval_run"(uuid, text) to service_role;

create or replace function "api"."get_eval_run"(run uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."get_eval_run"($1) $$;
revoke execute on function "api"."get_eval_run"(uuid) from public, anon, authenticated;
grant execute on function "api"."get_eval_run"(uuid) to service_role;

create or replace function "api"."list_eval_runs"(dataset uuid, max_rows integer default 50)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."list_eval_runs"($1, $2) $$;
revoke execute on function "api"."list_eval_runs"(uuid, integer) from public, anon, authenticated;
grant execute on function "api"."list_eval_runs"(uuid, integer) to service_role;

create or replace function "api"."list_eval_results"(run uuid, only_failed boolean default false, after uuid default null, max_rows integer default 100)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."list_eval_results"($1, $2, $3, $4) $$;
revoke execute on function "api"."list_eval_results"(uuid, boolean, uuid, integer) from public, anon, authenticated;
grant execute on function "api"."list_eval_results"(uuid, boolean, uuid, integer) to service_role;

create or replace function "api"."compare_eval_runs"(base uuid, candidate uuid, score_drop numeric default null, allow_mismatch boolean default false)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."compare_eval_runs"($1, $2, $3, $4) $$;
revoke execute on function "api"."compare_eval_runs"(uuid, uuid, numeric, boolean) from public, anon, authenticated;
grant execute on function "api"."compare_eval_runs"(uuid, uuid, numeric, boolean) to service_role;

create or replace function "api"."record_eval_calibration"(scorer jsonb, labels jsonb, tenant uuid default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."record_eval_calibration"($1, $2, $3) $$;
revoke execute on function "api"."record_eval_calibration"(jsonb, jsonb, uuid) from public, anon, authenticated;
grant execute on function "api"."record_eval_calibration"(jsonb, jsonb, uuid) to service_role;

create or replace function "api"."get_eval_calibration"(scorer jsonb, tenant uuid default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."get_eval_calibration"($1, $2) $$;
revoke execute on function "api"."get_eval_calibration"(jsonb, uuid) from public, anon, authenticated;
grant execute on function "api"."get_eval_calibration"(jsonb, uuid) to service_role;

create or replace function "api"."upsert_eval_monitor"(name text, sample_bps integer, scorers jsonb, tenant uuid default null, agent text default null, alert_below_bps integer default null, window_size integer default 100, enabled boolean default true, calibration jsonb default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."upsert_eval_monitor"($1, $2, $3, $4, $5, $6, $7, $8, $9) $$;
revoke execute on function "api"."upsert_eval_monitor"(text, integer, jsonb, uuid, text, integer, integer, boolean, jsonb) from public, anon, authenticated;
grant execute on function "api"."upsert_eval_monitor"(text, integer, jsonb, uuid, text, integer, integer, boolean, jsonb) to service_role;

create or replace function "api"."get_eval_monitor"(monitor uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."get_eval_monitor"($1) $$;
revoke execute on function "api"."get_eval_monitor"(uuid) from public, anon, authenticated;
grant execute on function "api"."get_eval_monitor"(uuid) to service_role;

create or replace function "api"."list_eval_monitors"(tenant uuid default null, max_rows integer default 200)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."list_eval_monitors"($1, $2) $$;
revoke execute on function "api"."list_eval_monitors"(uuid, integer) from public, anon, authenticated;
grant execute on function "api"."list_eval_monitors"(uuid, integer) to service_role;

create or replace function "api"."list_eval_monitor_samples"(monitor uuid, max_rows integer default 50)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."list_eval_monitor_samples"($1, $2) $$;
revoke execute on function "api"."list_eval_monitor_samples"(uuid, integer) from public, anon, authenticated;
grant execute on function "api"."list_eval_monitor_samples"(uuid, integer) to service_role;

create or replace function "api"."record_eval_monitor_score"(monitor uuid, run uuid, scores jsonb default '{}'::jsonb, error text default null)
returns void
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."record_eval_monitor_score"($1, $2, $3, $4) $$;
revoke execute on function "api"."record_eval_monitor_score"(uuid, uuid, jsonb, text) from public, anon, authenticated;
grant execute on function "api"."record_eval_monitor_score"(uuid, uuid, jsonb, text) to service_role;

create or replace function "api"."get_eval_monitor_health"(monitor uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."get_eval_monitor_health"($1) $$;
revoke execute on function "api"."get_eval_monitor_health"(uuid) from public, anon, authenticated;
grant execute on function "api"."get_eval_monitor_health"(uuid) to service_role;

create or replace function "api"."acknowledge_eval_monitor_status"(monitor uuid, status text)
returns void
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."acknowledge_eval_monitor_status"($1, $2) $$;
revoke execute on function "api"."acknowledge_eval_monitor_status"(uuid, text) from public, anon, authenticated;
grant execute on function "api"."acknowledge_eval_monitor_status"(uuid, text) to service_role;

-- ==== api schema: data supabase/better-supabase-data/900_better_supabase_182_ai_evals.sql
-- better-supabase module: ai-evals
-- @bsb-block-data ai-evals
-- @bsb-hash sha256:897a6593f7fe28e47e0970dc6530a04a5c0600f6d6d4131e3fcad3d00556f8be
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('ai-evals', 3, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== over the app's tables: schema supabase/schemas/900_better_supabase_182_ai_evals.sql
-- better-supabase module: ai-evals
-- @bsb-block ai-evals@3 managed
-- @bsb-hash sha256:0db2cc57f52117e9dc34baa293488c917fcec6c1b2af8655284811f783825806
-- Evaluation datasets of inputs and expected outputs (imported or taken from rated ai-chat replies), runs against a prompt version and model, a score per scorer and item, and a regression compare between two runs. A judge is calibrated against human labels, and a monitor scores a sample of finished ai-chat runs. Only the service role reads and writes them.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Evaluation datasets and runs. A dataset holds items (an input and, when
-- known, the expected output); a run replays the items against one prompt
-- version and model and keeps a score per scorer for each item. Inputs and
-- outputs can hold user content, so only the service role reads and writes
-- them.
-- better_supabase.eval_datasets is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."eval_datasets" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."eval_datasets" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."eval_datasets" add column if not exists "name" text constraint bsb_eval_datasets_name_check check ("name" ~ '^[a-z0-9][a-z0-9_.:/-]{0,127}$');
alter table "better_supabase"."eval_datasets" add column if not exists "description" text constraint bsb_eval_datasets_description_check check (length("description") <= 2000);
alter table "better_supabase"."eval_datasets" add column if not exists "created_at" timestamptz not null default now();
create index if not exists "eval_datasets_id_idx" on "better_supabase"."eval_datasets" ("id");
create unique index if not exists "bsb_eval_datasets_key" on "better_supabase"."eval_datasets" ((coalesce("tenant_id"::text, '')), "name");
alter table "better_supabase"."eval_datasets" enable row level security;
grant all on "better_supabase"."eval_datasets" to service_role;

-- better_supabase.eval_items is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."eval_items" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."eval_items" add column if not exists "dataset_id" uuid references "better_supabase"."eval_datasets" ("id") on delete cascade;
alter table "better_supabase"."eval_items" add column if not exists "input" jsonb;
alter table "better_supabase"."eval_items" add column if not exists "expected" jsonb;
alter table "better_supabase"."eval_items" add column if not exists "metadata" jsonb not null default '{}'::jsonb constraint bsb_eval_items_metadata_check check (jsonb_typeof("metadata") = 'object');
alter table "better_supabase"."eval_items" add column if not exists "source_chat_id" text;
alter table "better_supabase"."eval_items" add column if not exists "source_message_id" text;
alter table "better_supabase"."eval_items" add column if not exists "split" text not null default 'main' constraint bsb_eval_items_split_check check ("split" in ('main', 'holdout'));
alter table "better_supabase"."eval_items" add column if not exists "created_at" timestamptz not null default now();
create index if not exists "eval_items_id_idx" on "better_supabase"."eval_items" ("id");
alter table "better_supabase"."eval_items" add column if not exists "split" text not null default 'main' constraint bsb_eval_items_split_check1 check ("split" in ('main', 'holdout'));
create index if not exists "eval_items_dataset_idx" on "better_supabase"."eval_items" ("dataset_id", "id");
create unique index if not exists "bsb_eval_items_source_key" on "better_supabase"."eval_items" ("dataset_id", "source_chat_id", "source_message_id") where "source_chat_id" is not null;
alter table "better_supabase"."eval_items" enable row level security;
grant all on "better_supabase"."eval_items" to service_role;

-- better_supabase.eval_runs is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."eval_runs" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."eval_runs" add column if not exists "dataset_id" uuid references "better_supabase"."eval_datasets" ("id") on delete cascade;
alter table "better_supabase"."eval_runs" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."eval_runs" add column if not exists "prompt_name" text;
alter table "better_supabase"."eval_runs" add column if not exists "prompt_version" integer constraint bsb_eval_runs_prompt_version_check check ("prompt_version" >= 1);
alter table "better_supabase"."eval_runs" add column if not exists "model" text;
alter table "better_supabase"."eval_runs" add column if not exists "config" jsonb not null default '{}'::jsonb constraint bsb_eval_runs_config_check check (jsonb_typeof("config") = 'object');
alter table "better_supabase"."eval_runs" add column if not exists "scorers" jsonb not null default '[]'::jsonb constraint bsb_eval_runs_scorers_check check (jsonb_typeof("scorers") = 'array');
alter table "better_supabase"."eval_runs" add column if not exists "scorer_hash" text;
alter table "better_supabase"."eval_runs" add column if not exists "split" text not null default 'main' constraint bsb_eval_runs_split_check check ("split" in ('main', 'holdout'));
alter table "better_supabase"."eval_runs" add column if not exists "status" text not null default 'running' constraint bsb_eval_runs_status_check check ("status" in ('running', 'completed', 'failed', 'cancelled'));
alter table "better_supabase"."eval_runs" add column if not exists "summary" jsonb;
alter table "better_supabase"."eval_runs" add column if not exists "created_at" timestamptz not null default now();
alter table "better_supabase"."eval_runs" add column if not exists "finished_at" timestamptz;
create index if not exists "eval_runs_id_idx" on "better_supabase"."eval_runs" ("id");
alter table "better_supabase"."eval_runs" add column if not exists "split" text not null default 'main' constraint bsb_eval_runs_split_check1 check ("split" in ('main', 'holdout'));
create index if not exists "eval_runs_dataset_idx" on "better_supabase"."eval_runs" ("dataset_id", "created_at" desc);
alter table "better_supabase"."eval_runs" enable row level security;
grant all on "better_supabase"."eval_runs" to service_role;

-- better_supabase.eval_results is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."eval_results" add column if not exists "run_id" uuid references "better_supabase"."eval_runs" ("id") on delete cascade;
alter table "better_supabase"."eval_results" add column if not exists "item_id" uuid references "better_supabase"."eval_items" ("id") on delete cascade;
alter table "better_supabase"."eval_results" add column if not exists "output" text;
alter table "better_supabase"."eval_results" add column if not exists "scores" jsonb not null default '{}'::jsonb constraint bsb_eval_results_scores_check check (jsonb_typeof("scores") = 'object');
alter table "better_supabase"."eval_results" add column if not exists "passed" boolean;
alter table "better_supabase"."eval_results" add column if not exists "error" text;
alter table "better_supabase"."eval_results" add column if not exists "latency_ms" integer constraint bsb_eval_results_latency_ms_check check ("latency_ms" >= 0);
alter table "better_supabase"."eval_results" add column if not exists "created_at" timestamptz not null default now();
create index if not exists "eval_results_run_id_idx" on "better_supabase"."eval_results" ("run_id");
create index if not exists "eval_results_item_idx" on "better_supabase"."eval_results" ("item_id");
alter table "better_supabase"."eval_results" enable row level security;
grant all on "better_supabase"."eval_results" to service_role;

-- Creates a dataset, or returns the one with that name for the tenant.
create or replace function "better_supabase"."create_eval_dataset"(name text, tenant uuid default null, description text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."eval_datasets"%rowtype;
begin
  insert into "better_supabase"."eval_datasets" ("tenant_id", "name", "description")
  values (create_eval_dataset.tenant, create_eval_dataset.name, create_eval_dataset.description)
  on conflict ((coalesce("tenant_id"::text, '')), "name") do update set
    "description" = coalesce(excluded."description", "better_supabase"."eval_datasets"."description")
  returning * into v_row;
  return jsonb_build_object('id', v_row."id", 'tenant_id', v_row."tenant_id", 'name', v_row."name", 'description', v_row."description", 'created_at', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."create_eval_dataset"(text, uuid, text) from public, anon, authenticated;
grant execute on function "better_supabase"."create_eval_dataset"(text, uuid, text) to service_role;

-- The dataset with that id, or null. The service role's caller compares its
-- tenant with the dataset's before it touches the items. It runs as invoker:
-- only the service role may call it, and the service role reads the table.
create or replace function "better_supabase"."get_eval_dataset"(dataset uuid)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."eval_datasets"%rowtype;
begin
  select x.* into v_row from "better_supabase"."eval_datasets" x where x."id" = get_eval_dataset.dataset;
  if not found then
    return null;
  end if;
  return jsonb_build_object('id', v_row."id", 'tenant_id', v_row."tenant_id", 'name', v_row."name", 'description', v_row."description", 'created_at', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."get_eval_dataset"(uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."get_eval_dataset"(uuid) to service_role;

-- One page of a tenant's datasets (the system's when tenant is null), in name
-- order, each with its item count, run count and the time of its latest run.
-- after is the last name of the previous page. It runs as invoker for the same
-- reason as get_eval_dataset.
create or replace function "better_supabase"."list_eval_datasets"(tenant uuid default null, after text default null, max_rows integer default 50)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_size integer := least(greatest(coalesce(list_eval_datasets.max_rows, 50), 1), 200);
  v_items jsonb;
  v_more boolean;
begin
  select coalesce(jsonb_agg(n.item order by n.name), '[]'::jsonb) into v_items
  from (
    select x."name" as name, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'name', x."name", 'description', x."description", 'created_at', x."created_at") || jsonb_build_object(
      'item_count', (select count(*) from "better_supabase"."eval_items" i where i."dataset_id" = x."id"),
      'run_count', (select count(*) from "better_supabase"."eval_runs" r where r."dataset_id" = x."id"),
      'last_run_at', (select max(r."created_at") from "better_supabase"."eval_runs" r where r."dataset_id" = x."id")
    ) as item
    from "better_supabase"."eval_datasets" x
    where coalesce(x."tenant_id"::text, '') = coalesce(list_eval_datasets.tenant::text, '')
      and (list_eval_datasets.after is null or x."name" > list_eval_datasets.after)
    order by x."name"
    limit v_size + 1
  ) n;
  v_more := jsonb_array_length(v_items) > v_size;
  if v_more then
    v_items := v_items - v_size;
  end if;
  return jsonb_build_object(
    'items', v_items,
    'hasMore', v_more,
    'nextCursor', case when v_more then jsonb_build_array(v_items -> (v_size - 1) ->> 'name') else null end
  );
end;
$$;
revoke execute on function "better_supabase"."list_eval_datasets"(uuid, text, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."list_eval_datasets"(uuid, text, integer) to service_role;

-- A tenant's datasets (the system's when tenant is null) as a keyset page (ADR
-- 1077), by name, each with its item count, run count and latest run. filters
-- is { id (a uuid or a list), search (name), sort (name, createdAt,
-- lastRunAt), direction, facet, count, limit, after, paged, total,
-- totalCap }. It runs as invoker: only the service role calls it.
create or replace function "better_supabase"."page_eval_datasets"(tenant uuid default null, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_eval_datasets.filters, '{}'::jsonb);
  v_search text := case when nullif(trim(v_filters ->> 'search'), '') is null then null
    else '%' || replace(replace(replace(trim(v_filters ->> 'search'), '\', '\\'), '%', '\%'), '_', '\_') || '%' end;
  v_limit integer := least(greatest(coalesce((v_filters ->> 'limit')::integer, 50), 1), 200);
  v_after jsonb := v_filters -> 'after';
  v_paged boolean := coalesce((v_filters ->> 'paged')::boolean, false);
  v_total_cap integer := least(greatest(coalesce((v_filters ->> 'totalCap')::integer, 10000), 1), 100000);
  v_items jsonb;
  v_more boolean;
  v_next jsonb;
  v_total integer;
  v_sort text := nullif(v_filters ->> 'sort', '');
  v_dir text := nullif(v_filters ->> 'direction', '');
  v_facet text := nullif(v_filters ->> 'facet', '');
  v_count boolean := coalesce((v_filters ->> 'count')::boolean, false);
  v_result jsonb;
begin
  if exists (
      select 1
      from jsonb_array_elements_text(
        case
          when jsonb_typeof(v_filters -> 'id') = 'array' then v_filters -> 'id'
          when jsonb_typeof(v_filters -> 'id') in ('string', 'number') then jsonb_build_array(v_filters -> 'id')
          else '[]'::jsonb
        end
      ) s
      where s !~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$'
    ) then
    raise exception 'id is a uuid' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  if v_count then
    select count(*) into v_total from (
      select 1 from "better_supabase"."eval_datasets" x
      where coalesce(x."tenant_id"::text, '') = coalesce(page_eval_datasets.tenant::text, '')
        and (
      not (
        v_filters -> 'id' is not null
        and jsonb_typeof(v_filters -> 'id') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'id') = 'array'
          and jsonb_array_length(v_filters -> 'id') = 0
        )
      )
      or x."id" = any((case
        when jsonb_typeof(v_filters -> 'id') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'id'))
        else array[v_filters ->> 'id']
      end)::uuid[])
    )
        and (v_search is null or x."name" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('name', 'createdAt', 'lastRunAt') then
    raise exception 'sort is one of name, createdAt, lastRunAt' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'name', x."name", 'description', x."description", 'created_at', x."created_at") || jsonb_build_object(
      'item_count', (select count(*) from "better_supabase"."eval_items" i where i."dataset_id" = x."id"),
      'run_count', (select count(*) from "better_supabase"."eval_runs" y where y."dataset_id" = x."id"),
      'last_run_at', (select max(y."created_at") from "better_supabase"."eval_runs" y where y."dataset_id" = x."id")
    ) as j, jsonb_build_array((x."name")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."eval_datasets" x
      where coalesce(x."tenant_id"::text, '') = coalesce(page_eval_datasets.tenant::text, '')
        and (
      not (
        v_filters -> 'id' is not null
        and jsonb_typeof(v_filters -> 'id') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'id') = 'array'
          and jsonb_array_length(v_filters -> 'id') = 0
        )
      )
      or x."id" = any((case
        when jsonb_typeof(v_filters -> 'id') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'id'))
        else array[v_filters ->> 'id']
      end)::uuid[])
    )
        and (v_search is null or x."name" ilike v_search)
        and (v_after is null or (x."name", x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by x."name" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'name', x."name", 'description', x."description", 'created_at', x."created_at") || jsonb_build_object(
      'item_count', (select count(*) from "better_supabase"."eval_items" i where i."dataset_id" = x."id"),
      'run_count', (select count(*) from "better_supabase"."eval_runs" y where y."dataset_id" = x."id"),
      'last_run_at', (select max(y."created_at") from "better_supabase"."eval_runs" y where y."dataset_id" = x."id")
    ) as j, jsonb_build_array((x."name")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."eval_datasets" x
      where coalesce(x."tenant_id"::text, '') = coalesce(page_eval_datasets.tenant::text, '')
        and (
      not (
        v_filters -> 'id' is not null
        and jsonb_typeof(v_filters -> 'id') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'id') = 'array'
          and jsonb_array_length(v_filters -> 'id') = 0
        )
      )
      or x."id" = any((case
        when jsonb_typeof(v_filters -> 'id') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'id'))
        else array[v_filters ->> 'id']
      end)::uuid[])
    )
        and (v_search is null or x."name" ilike v_search)
        and (v_after is null or (
          x."name" <= (v_after ->> 0)::text
          and (
            (x."name" < (v_after ->> 0)::text)
            or (x."name" = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."name" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'name', x."name", 'description', x."description", 'created_at', x."created_at") || jsonb_build_object(
      'item_count', (select count(*) from "better_supabase"."eval_items" i where i."dataset_id" = x."id"),
      'run_count', (select count(*) from "better_supabase"."eval_runs" y where y."dataset_id" = x."id"),
      'last_run_at', (select max(y."created_at") from "better_supabase"."eval_runs" y where y."dataset_id" = x."id")
    ) as j, jsonb_build_array((x."name")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."eval_datasets" x
      where coalesce(x."tenant_id"::text, '') = coalesce(page_eval_datasets.tenant::text, '')
        and (
      not (
        v_filters -> 'id' is not null
        and jsonb_typeof(v_filters -> 'id') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'id') = 'array'
          and jsonb_array_length(v_filters -> 'id') = 0
        )
      )
      or x."id" = any((case
        when jsonb_typeof(v_filters -> 'id') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'id'))
        else array[v_filters ->> 'id']
      end)::uuid[])
    )
        and (v_search is null or x."name" ilike v_search)
        and (v_after is null or (x."name", x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by x."name" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'name', x."name", 'description', x."description", 'created_at', x."created_at") || jsonb_build_object(
      'item_count', (select count(*) from "better_supabase"."eval_items" i where i."dataset_id" = x."id"),
      'run_count', (select count(*) from "better_supabase"."eval_runs" y where y."dataset_id" = x."id"),
      'last_run_at', (select max(y."created_at") from "better_supabase"."eval_runs" y where y."dataset_id" = x."id")
    ) as j, jsonb_build_array((x."name")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."eval_datasets" x
      where coalesce(x."tenant_id"::text, '') = coalesce(page_eval_datasets.tenant::text, '')
        and (
      not (
        v_filters -> 'id' is not null
        and jsonb_typeof(v_filters -> 'id') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'id') = 'array'
          and jsonb_array_length(v_filters -> 'id') = 0
        )
      )
      or x."id" = any((case
        when jsonb_typeof(v_filters -> 'id') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'id'))
        else array[v_filters ->> 'id']
      end)::uuid[])
    )
        and (v_search is null or x."name" ilike v_search)
        and (v_after is null or (
          x."name" <= (v_after ->> 0)::text
          and (
            (x."name" < (v_after ->> 0)::text)
            or (x."name" = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."name" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'name', x."name", 'description', x."description", 'created_at', x."created_at") || jsonb_build_object(
      'item_count', (select count(*) from "better_supabase"."eval_items" i where i."dataset_id" = x."id"),
      'run_count', (select count(*) from "better_supabase"."eval_runs" y where y."dataset_id" = x."id"),
      'last_run_at', (select max(y."created_at") from "better_supabase"."eval_runs" y where y."dataset_id" = x."id")
    ) as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."eval_datasets" x
      where coalesce(x."tenant_id"::text, '') = coalesce(page_eval_datasets.tenant::text, '')
        and (
      not (
        v_filters -> 'id' is not null
        and jsonb_typeof(v_filters -> 'id') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'id') = 'array'
          and jsonb_array_length(v_filters -> 'id') = 0
        )
      )
      or x."id" = any((case
        when jsonb_typeof(v_filters -> 'id') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'id'))
        else array[v_filters ->> 'id']
      end)::uuid[])
    )
        and (v_search is null or x."name" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'name', x."name", 'description', x."description", 'created_at', x."created_at") || jsonb_build_object(
      'item_count', (select count(*) from "better_supabase"."eval_items" i where i."dataset_id" = x."id"),
      'run_count', (select count(*) from "better_supabase"."eval_runs" y where y."dataset_id" = x."id"),
      'last_run_at', (select max(y."created_at") from "better_supabase"."eval_runs" y where y."dataset_id" = x."id")
    ) as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."eval_datasets" x
      where coalesce(x."tenant_id"::text, '') = coalesce(page_eval_datasets.tenant::text, '')
        and (
      not (
        v_filters -> 'id' is not null
        and jsonb_typeof(v_filters -> 'id') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'id') = 'array'
          and jsonb_array_length(v_filters -> 'id') = 0
        )
      )
      or x."id" = any((case
        when jsonb_typeof(v_filters -> 'id') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'id'))
        else array[v_filters ->> 'id']
      end)::uuid[])
    )
        and (v_search is null or x."name" ilike v_search)
        and (v_after is null or (
          x."created_at" <= (v_after ->> 0)::timestamptz
          and (
            (x."created_at" < (v_after ->> 0)::timestamptz)
            or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'lastRunAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'name', x."name", 'description', x."description", 'created_at', x."created_at") || jsonb_build_object(
      'item_count', (select count(*) from "better_supabase"."eval_items" i where i."dataset_id" = x."id"),
      'run_count', (select count(*) from "better_supabase"."eval_runs" y where y."dataset_id" = x."id"),
      'last_run_at', (select max(y."created_at") from "better_supabase"."eval_runs" y where y."dataset_id" = x."id")
    ) as j, jsonb_build_array((coalesce((select max(y."created_at") from "better_supabase"."eval_runs" y where y."dataset_id" = x."id"), 'epoch'::timestamptz))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."eval_datasets" x
      where coalesce(x."tenant_id"::text, '') = coalesce(page_eval_datasets.tenant::text, '')
        and (
      not (
        v_filters -> 'id' is not null
        and jsonb_typeof(v_filters -> 'id') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'id') = 'array'
          and jsonb_array_length(v_filters -> 'id') = 0
        )
      )
      or x."id" = any((case
        when jsonb_typeof(v_filters -> 'id') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'id'))
        else array[v_filters ->> 'id']
      end)::uuid[])
    )
        and (v_search is null or x."name" ilike v_search)
        and (v_after is null or (coalesce((select max(y."created_at") from "better_supabase"."eval_runs" y where y."dataset_id" = x."id"), 'epoch'::timestamptz), x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by coalesce((select max(y."created_at") from "better_supabase"."eval_runs" y where y."dataset_id" = x."id"), 'epoch'::timestamptz) asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'lastRunAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'name', x."name", 'description', x."description", 'created_at', x."created_at") || jsonb_build_object(
      'item_count', (select count(*) from "better_supabase"."eval_items" i where i."dataset_id" = x."id"),
      'run_count', (select count(*) from "better_supabase"."eval_runs" y where y."dataset_id" = x."id"),
      'last_run_at', (select max(y."created_at") from "better_supabase"."eval_runs" y where y."dataset_id" = x."id")
    ) as j, jsonb_build_array((coalesce((select max(y."created_at") from "better_supabase"."eval_runs" y where y."dataset_id" = x."id"), 'epoch'::timestamptz))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."eval_datasets" x
      where coalesce(x."tenant_id"::text, '') = coalesce(page_eval_datasets.tenant::text, '')
        and (
      not (
        v_filters -> 'id' is not null
        and jsonb_typeof(v_filters -> 'id') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'id') = 'array'
          and jsonb_array_length(v_filters -> 'id') = 0
        )
      )
      or x."id" = any((case
        when jsonb_typeof(v_filters -> 'id') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'id'))
        else array[v_filters ->> 'id']
      end)::uuid[])
    )
        and (v_search is null or x."name" ilike v_search)
        and (v_after is null or (
          coalesce((select max(y."created_at") from "better_supabase"."eval_runs" y where y."dataset_id" = x."id"), 'epoch'::timestamptz) <= (v_after ->> 0)::timestamptz
          and (
            (coalesce((select max(y."created_at") from "better_supabase"."eval_runs" y where y."dataset_id" = x."id"), 'epoch'::timestamptz) < (v_after ->> 0)::timestamptz)
            or (coalesce((select max(y."created_at") from "better_supabase"."eval_runs" y where y."dataset_id" = x."id"), 'epoch'::timestamptz) = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by coalesce((select max(y."created_at") from "better_supabase"."eval_runs" y where y."dataset_id" = x."id"), 'epoch'::timestamptz) desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."eval_datasets" x
      where coalesce(x."tenant_id"::text, '') = coalesce(page_eval_datasets.tenant::text, '')
        and (
      not (
        v_filters -> 'id' is not null
        and jsonb_typeof(v_filters -> 'id') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'id') = 'array'
          and jsonb_array_length(v_filters -> 'id') = 0
        )
      )
      or x."id" = any((case
        when jsonb_typeof(v_filters -> 'id') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'id'))
        else array[v_filters ->> 'id']
      end)::uuid[])
    )
        and (v_search is null or x."name" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."page_eval_datasets"(uuid, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."page_eval_datasets"(uuid, jsonb) to service_role;

-- A tenant's runs (the system's when tenant is null) as a keyset page (ADR
-- 1077), newest first. filters is { datasetId (a uuid or a list), status,
-- model, promptName (a value or a list), search (prompt name, model), sort
-- (createdAt, finishedAt), direction, facet, count, limit, after,
-- paged, total, totalCap }.
create or replace function "better_supabase"."page_eval_runs"(tenant uuid default null, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_eval_runs.filters, '{}'::jsonb);
  v_search text := case when nullif(trim(v_filters ->> 'search'), '') is null then null
    else '%' || replace(replace(replace(trim(v_filters ->> 'search'), '\', '\\'), '%', '\%'), '_', '\_') || '%' end;
  v_limit integer := least(greatest(coalesce((v_filters ->> 'limit')::integer, 50), 1), 200);
  v_after jsonb := v_filters -> 'after';
  v_paged boolean := coalesce((v_filters ->> 'paged')::boolean, false);
  v_total_cap integer := least(greatest(coalesce((v_filters ->> 'totalCap')::integer, 10000), 1), 100000);
  v_items jsonb;
  v_more boolean;
  v_next jsonb;
  v_total integer;
  v_sort text := nullif(v_filters ->> 'sort', '');
  v_dir text := nullif(v_filters ->> 'direction', '');
  v_facet text := nullif(v_filters ->> 'facet', '');
  v_count boolean := coalesce((v_filters ->> 'count')::boolean, false);
  v_result jsonb;
begin
  if exists (
      select 1
      from jsonb_array_elements_text(
        case
          when jsonb_typeof(v_filters -> 'datasetId') = 'array' then v_filters -> 'datasetId'
          when jsonb_typeof(v_filters -> 'datasetId') in ('string', 'number') then jsonb_build_array(v_filters -> 'datasetId')
          else '[]'::jsonb
        end
      ) s
      where s !~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$'
    ) then
    raise exception 'datasetId is a uuid' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('status', 'model', 'promptName') then
      raise exception 'facet is one of status, model, promptName' using errcode = '22023', hint = 'AI_EVAL_INVALID';
    end if;
    with s as (
      select (case v_facet when 'status' then (x."status")::text when 'model' then (x."model")::text when 'promptName' then (x."prompt_name")::text end) as v
      from "better_supabase"."eval_runs" x
      where coalesce(x."tenant_id"::text, '') = coalesce(page_eval_runs.tenant::text, '')
        and (
      not (
        v_filters -> 'datasetId' is not null
        and jsonb_typeof(v_filters -> 'datasetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'datasetId') = 'array'
          and jsonb_array_length(v_filters -> 'datasetId') = 0
        )
      )
      or x."dataset_id" = any((case
        when jsonb_typeof(v_filters -> 'datasetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'datasetId'))
        else array[v_filters ->> 'datasetId']
      end)::uuid[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'model' is not null
        and jsonb_typeof(v_filters -> 'model') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'model') = 'array'
          and jsonb_array_length(v_filters -> 'model') = 0
        )
      )
      or (x."model")::text = any((case
        when jsonb_typeof(v_filters -> 'model') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'model'))
        else array[v_filters ->> 'model']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'promptName' is not null
        and jsonb_typeof(v_filters -> 'promptName') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'promptName') = 'array'
          and jsonb_array_length(v_filters -> 'promptName') = 0
        )
      )
      or (x."prompt_name")::text = any((case
        when jsonb_typeof(v_filters -> 'promptName') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'promptName'))
        else array[v_filters ->> 'promptName']
      end)::text[])
    )
        and (v_search is null or x."prompt_name" ilike v_search or x."model" ilike v_search)
      limit v_total_cap + 1
    )
    select jsonb_build_object('facet', v_facet, 'values', coalesce(jsonb_agg(jsonb_build_object('value', g.v, 'count', jsonb_build_object('value', g.n, 'exact', g.exact)) order by g.n desc, g.v), '[]'::jsonb))
    into v_result
    from (
      select s.v, count(*) as n, (select count(*) from s) <= v_total_cap as exact
      from s where s.v is not null group by s.v order by n desc, s.v limit 100
    ) g;
    return v_result;
  end if;
  if v_count then
    select count(*) into v_total from (
      select 1 from "better_supabase"."eval_runs" x
      where coalesce(x."tenant_id"::text, '') = coalesce(page_eval_runs.tenant::text, '')
        and (
      not (
        v_filters -> 'datasetId' is not null
        and jsonb_typeof(v_filters -> 'datasetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'datasetId') = 'array'
          and jsonb_array_length(v_filters -> 'datasetId') = 0
        )
      )
      or x."dataset_id" = any((case
        when jsonb_typeof(v_filters -> 'datasetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'datasetId'))
        else array[v_filters ->> 'datasetId']
      end)::uuid[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'model' is not null
        and jsonb_typeof(v_filters -> 'model') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'model') = 'array'
          and jsonb_array_length(v_filters -> 'model') = 0
        )
      )
      or (x."model")::text = any((case
        when jsonb_typeof(v_filters -> 'model') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'model'))
        else array[v_filters ->> 'model']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'promptName' is not null
        and jsonb_typeof(v_filters -> 'promptName') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'promptName') = 'array'
          and jsonb_array_length(v_filters -> 'promptName') = 0
        )
      )
      or (x."prompt_name")::text = any((case
        when jsonb_typeof(v_filters -> 'promptName') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'promptName'))
        else array[v_filters ->> 'promptName']
      end)::text[])
    )
        and (v_search is null or x."prompt_name" ilike v_search or x."model" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('createdAt', 'finishedAt') then
    raise exception 'sort is one of createdAt, finishedAt' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'dataset_id', x."dataset_id", 'tenant_id', x."tenant_id", 'prompt_name', x."prompt_name", 'prompt_version', x."prompt_version", 'model', x."model", 'config', x."config", 'scorers', x."scorers", 'scorer_hash', x."scorer_hash", 'split', x."split", 'status', x."status", 'summary', x."summary", 'created_at', x."created_at", 'finished_at', x."finished_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."eval_runs" x
      where coalesce(x."tenant_id"::text, '') = coalesce(page_eval_runs.tenant::text, '')
        and (
      not (
        v_filters -> 'datasetId' is not null
        and jsonb_typeof(v_filters -> 'datasetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'datasetId') = 'array'
          and jsonb_array_length(v_filters -> 'datasetId') = 0
        )
      )
      or x."dataset_id" = any((case
        when jsonb_typeof(v_filters -> 'datasetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'datasetId'))
        else array[v_filters ->> 'datasetId']
      end)::uuid[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'model' is not null
        and jsonb_typeof(v_filters -> 'model') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'model') = 'array'
          and jsonb_array_length(v_filters -> 'model') = 0
        )
      )
      or (x."model")::text = any((case
        when jsonb_typeof(v_filters -> 'model') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'model'))
        else array[v_filters ->> 'model']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'promptName' is not null
        and jsonb_typeof(v_filters -> 'promptName') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'promptName') = 'array'
          and jsonb_array_length(v_filters -> 'promptName') = 0
        )
      )
      or (x."prompt_name")::text = any((case
        when jsonb_typeof(v_filters -> 'promptName') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'promptName'))
        else array[v_filters ->> 'promptName']
      end)::text[])
    )
        and (v_search is null or x."prompt_name" ilike v_search or x."model" ilike v_search)
        and (v_after is null or (
          x."created_at" >= (v_after ->> 0)::timestamptz
          and (
            (x."created_at" > (v_after ->> 0)::timestamptz)
            or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by x."created_at" asc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'dataset_id', x."dataset_id", 'tenant_id', x."tenant_id", 'prompt_name', x."prompt_name", 'prompt_version', x."prompt_version", 'model', x."model", 'config', x."config", 'scorers', x."scorers", 'scorer_hash', x."scorer_hash", 'split', x."split", 'status', x."status", 'summary', x."summary", 'created_at', x."created_at", 'finished_at', x."finished_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."eval_runs" x
      where coalesce(x."tenant_id"::text, '') = coalesce(page_eval_runs.tenant::text, '')
        and (
      not (
        v_filters -> 'datasetId' is not null
        and jsonb_typeof(v_filters -> 'datasetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'datasetId') = 'array'
          and jsonb_array_length(v_filters -> 'datasetId') = 0
        )
      )
      or x."dataset_id" = any((case
        when jsonb_typeof(v_filters -> 'datasetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'datasetId'))
        else array[v_filters ->> 'datasetId']
      end)::uuid[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'model' is not null
        and jsonb_typeof(v_filters -> 'model') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'model') = 'array'
          and jsonb_array_length(v_filters -> 'model') = 0
        )
      )
      or (x."model")::text = any((case
        when jsonb_typeof(v_filters -> 'model') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'model'))
        else array[v_filters ->> 'model']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'promptName' is not null
        and jsonb_typeof(v_filters -> 'promptName') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'promptName') = 'array'
          and jsonb_array_length(v_filters -> 'promptName') = 0
        )
      )
      or (x."prompt_name")::text = any((case
        when jsonb_typeof(v_filters -> 'promptName') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'promptName'))
        else array[v_filters ->> 'promptName']
      end)::text[])
    )
        and (v_search is null or x."prompt_name" ilike v_search or x."model" ilike v_search)
        and (v_after is null or (x."created_at", x."id") < ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" desc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'dataset_id', x."dataset_id", 'tenant_id', x."tenant_id", 'prompt_name', x."prompt_name", 'prompt_version', x."prompt_version", 'model', x."model", 'config', x."config", 'scorers', x."scorers", 'scorer_hash', x."scorer_hash", 'split', x."split", 'status', x."status", 'summary', x."summary", 'created_at', x."created_at", 'finished_at', x."finished_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."eval_runs" x
      where coalesce(x."tenant_id"::text, '') = coalesce(page_eval_runs.tenant::text, '')
        and (
      not (
        v_filters -> 'datasetId' is not null
        and jsonb_typeof(v_filters -> 'datasetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'datasetId') = 'array'
          and jsonb_array_length(v_filters -> 'datasetId') = 0
        )
      )
      or x."dataset_id" = any((case
        when jsonb_typeof(v_filters -> 'datasetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'datasetId'))
        else array[v_filters ->> 'datasetId']
      end)::uuid[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'model' is not null
        and jsonb_typeof(v_filters -> 'model') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'model') = 'array'
          and jsonb_array_length(v_filters -> 'model') = 0
        )
      )
      or (x."model")::text = any((case
        when jsonb_typeof(v_filters -> 'model') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'model'))
        else array[v_filters ->> 'model']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'promptName' is not null
        and jsonb_typeof(v_filters -> 'promptName') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'promptName') = 'array'
          and jsonb_array_length(v_filters -> 'promptName') = 0
        )
      )
      or (x."prompt_name")::text = any((case
        when jsonb_typeof(v_filters -> 'promptName') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'promptName'))
        else array[v_filters ->> 'promptName']
      end)::text[])
    )
        and (v_search is null or x."prompt_name" ilike v_search or x."model" ilike v_search)
        and (v_after is null or (
          x."created_at" >= (v_after ->> 0)::timestamptz
          and (
            (x."created_at" > (v_after ->> 0)::timestamptz)
            or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by x."created_at" asc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'dataset_id', x."dataset_id", 'tenant_id', x."tenant_id", 'prompt_name', x."prompt_name", 'prompt_version', x."prompt_version", 'model', x."model", 'config', x."config", 'scorers', x."scorers", 'scorer_hash', x."scorer_hash", 'split', x."split", 'status', x."status", 'summary', x."summary", 'created_at', x."created_at", 'finished_at', x."finished_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."eval_runs" x
      where coalesce(x."tenant_id"::text, '') = coalesce(page_eval_runs.tenant::text, '')
        and (
      not (
        v_filters -> 'datasetId' is not null
        and jsonb_typeof(v_filters -> 'datasetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'datasetId') = 'array'
          and jsonb_array_length(v_filters -> 'datasetId') = 0
        )
      )
      or x."dataset_id" = any((case
        when jsonb_typeof(v_filters -> 'datasetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'datasetId'))
        else array[v_filters ->> 'datasetId']
      end)::uuid[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'model' is not null
        and jsonb_typeof(v_filters -> 'model') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'model') = 'array'
          and jsonb_array_length(v_filters -> 'model') = 0
        )
      )
      or (x."model")::text = any((case
        when jsonb_typeof(v_filters -> 'model') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'model'))
        else array[v_filters ->> 'model']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'promptName' is not null
        and jsonb_typeof(v_filters -> 'promptName') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'promptName') = 'array'
          and jsonb_array_length(v_filters -> 'promptName') = 0
        )
      )
      or (x."prompt_name")::text = any((case
        when jsonb_typeof(v_filters -> 'promptName') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'promptName'))
        else array[v_filters ->> 'promptName']
      end)::text[])
    )
        and (v_search is null or x."prompt_name" ilike v_search or x."model" ilike v_search)
        and (v_after is null or (x."created_at", x."id") < ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" desc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'finishedAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'dataset_id', x."dataset_id", 'tenant_id', x."tenant_id", 'prompt_name', x."prompt_name", 'prompt_version', x."prompt_version", 'model', x."model", 'config', x."config", 'scorers', x."scorers", 'scorer_hash', x."scorer_hash", 'split', x."split", 'status', x."status", 'summary', x."summary", 'created_at', x."created_at", 'finished_at', x."finished_at") as j, jsonb_build_array((coalesce(x."finished_at", 'epoch'::timestamptz))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."eval_runs" x
      where coalesce(x."tenant_id"::text, '') = coalesce(page_eval_runs.tenant::text, '')
        and (
      not (
        v_filters -> 'datasetId' is not null
        and jsonb_typeof(v_filters -> 'datasetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'datasetId') = 'array'
          and jsonb_array_length(v_filters -> 'datasetId') = 0
        )
      )
      or x."dataset_id" = any((case
        when jsonb_typeof(v_filters -> 'datasetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'datasetId'))
        else array[v_filters ->> 'datasetId']
      end)::uuid[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'model' is not null
        and jsonb_typeof(v_filters -> 'model') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'model') = 'array'
          and jsonb_array_length(v_filters -> 'model') = 0
        )
      )
      or (x."model")::text = any((case
        when jsonb_typeof(v_filters -> 'model') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'model'))
        else array[v_filters ->> 'model']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'promptName' is not null
        and jsonb_typeof(v_filters -> 'promptName') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'promptName') = 'array'
          and jsonb_array_length(v_filters -> 'promptName') = 0
        )
      )
      or (x."prompt_name")::text = any((case
        when jsonb_typeof(v_filters -> 'promptName') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'promptName'))
        else array[v_filters ->> 'promptName']
      end)::text[])
    )
        and (v_search is null or x."prompt_name" ilike v_search or x."model" ilike v_search)
        and (v_after is null or (
          coalesce(x."finished_at", 'epoch'::timestamptz) >= (v_after ->> 0)::timestamptz
          and (
            (coalesce(x."finished_at", 'epoch'::timestamptz) > (v_after ->> 0)::timestamptz)
            or (coalesce(x."finished_at", 'epoch'::timestamptz) = (v_after ->> 0)::timestamptz and x."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by coalesce(x."finished_at", 'epoch'::timestamptz) asc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'finishedAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'dataset_id', x."dataset_id", 'tenant_id', x."tenant_id", 'prompt_name', x."prompt_name", 'prompt_version', x."prompt_version", 'model', x."model", 'config', x."config", 'scorers', x."scorers", 'scorer_hash', x."scorer_hash", 'split', x."split", 'status', x."status", 'summary', x."summary", 'created_at', x."created_at", 'finished_at', x."finished_at") as j, jsonb_build_array((coalesce(x."finished_at", 'epoch'::timestamptz))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."eval_runs" x
      where coalesce(x."tenant_id"::text, '') = coalesce(page_eval_runs.tenant::text, '')
        and (
      not (
        v_filters -> 'datasetId' is not null
        and jsonb_typeof(v_filters -> 'datasetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'datasetId') = 'array'
          and jsonb_array_length(v_filters -> 'datasetId') = 0
        )
      )
      or x."dataset_id" = any((case
        when jsonb_typeof(v_filters -> 'datasetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'datasetId'))
        else array[v_filters ->> 'datasetId']
      end)::uuid[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'model' is not null
        and jsonb_typeof(v_filters -> 'model') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'model') = 'array'
          and jsonb_array_length(v_filters -> 'model') = 0
        )
      )
      or (x."model")::text = any((case
        when jsonb_typeof(v_filters -> 'model') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'model'))
        else array[v_filters ->> 'model']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'promptName' is not null
        and jsonb_typeof(v_filters -> 'promptName') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'promptName') = 'array'
          and jsonb_array_length(v_filters -> 'promptName') = 0
        )
      )
      or (x."prompt_name")::text = any((case
        when jsonb_typeof(v_filters -> 'promptName') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'promptName'))
        else array[v_filters ->> 'promptName']
      end)::text[])
    )
        and (v_search is null or x."prompt_name" ilike v_search or x."model" ilike v_search)
        and (v_after is null or (coalesce(x."finished_at", 'epoch'::timestamptz), x."id") < ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by coalesce(x."finished_at", 'epoch'::timestamptz) desc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."eval_runs" x
      where coalesce(x."tenant_id"::text, '') = coalesce(page_eval_runs.tenant::text, '')
        and (
      not (
        v_filters -> 'datasetId' is not null
        and jsonb_typeof(v_filters -> 'datasetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'datasetId') = 'array'
          and jsonb_array_length(v_filters -> 'datasetId') = 0
        )
      )
      or x."dataset_id" = any((case
        when jsonb_typeof(v_filters -> 'datasetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'datasetId'))
        else array[v_filters ->> 'datasetId']
      end)::uuid[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'model' is not null
        and jsonb_typeof(v_filters -> 'model') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'model') = 'array'
          and jsonb_array_length(v_filters -> 'model') = 0
        )
      )
      or (x."model")::text = any((case
        when jsonb_typeof(v_filters -> 'model') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'model'))
        else array[v_filters ->> 'model']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'promptName' is not null
        and jsonb_typeof(v_filters -> 'promptName') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'promptName') = 'array'
          and jsonb_array_length(v_filters -> 'promptName') = 0
        )
      )
      or (x."prompt_name")::text = any((case
        when jsonb_typeof(v_filters -> 'promptName') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'promptName'))
        else array[v_filters ->> 'promptName']
      end)::text[])
    )
        and (v_search is null or x."prompt_name" ilike v_search or x."model" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."page_eval_runs"(uuid, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."page_eval_runs"(uuid, jsonb) to service_role;

-- Adds items, each an object with input and optionally expected, metadata and
-- split (main or holdout). Returns the number added; a dataset holds at most 5000.
create or replace function "better_supabase"."create_eval_items"(dataset uuid, items jsonb)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_count integer;
begin
  if not exists (select 1 from "better_supabase"."eval_datasets" x where x."id" = create_eval_items.dataset) then
    raise exception 'No eval dataset %', create_eval_items.dataset using errcode = 'P0002', hint = 'AI_EVAL_DATASET_NOT_FOUND';
  end if;
  if jsonb_typeof(create_eval_items.items) is distinct from 'array' then
    raise exception 'items must be a JSON array' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  if exists (select 1 from jsonb_array_elements(create_eval_items.items) e where jsonb_typeof(e.value) <> 'object' or not (e.value ? 'input')) then
    raise exception 'every item needs an input' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  if exists (select 1 from jsonb_array_elements(create_eval_items.items) e where coalesce(e.value ->> 'split', 'main') not in ('main', 'holdout')) then
    raise exception 'split must be main or holdout' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  if (select count(*) from "better_supabase"."eval_items" x where x."dataset_id" = create_eval_items.dataset) + jsonb_array_length(create_eval_items.items) > 5000 then
    raise exception 'A dataset holds at most 5000 items' using errcode = '54000', hint = 'AI_EVAL_DATASET_FULL';
  end if;
  insert into "better_supabase"."eval_items" ("dataset_id", "input", "expected", "metadata", "split")
  select create_eval_items.dataset, e.value -> 'input', e.value -> 'expected', coalesce(e.value -> 'metadata', '{}'::jsonb), coalesce(e.value ->> 'split', 'main')
  from jsonb_array_elements(create_eval_items.items) e;
  get diagnostics v_count = row_count;
  return v_count;
end;
$$;
revoke execute on function "better_supabase"."create_eval_items"(uuid, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."create_eval_items"(uuid, jsonb) to service_role;

-- Needs the ai-chat block, which is not installed here.
create or replace function "better_supabase"."create_eval_items_from_feedback"(dataset uuid, rating integer default -1, since timestamptz default null, max_rows integer default 100)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
begin
  raise exception 'create_eval_items_from_feedback needs the ai-chat block' using errcode = '55000', hint = 'AI_EVAL_FEEDBACK_UNAVAILABLE';
end;
$$;
revoke execute on function "better_supabase"."create_eval_items_from_feedback"(uuid, integer, timestamptz, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."create_eval_items_from_feedback"(uuid, integer, timestamptz, integer) to service_role;

-- The items of a dataset in id order after the given id. With pending_run,
-- only the items of that run's split that it has no result for yet, so a job
-- can resume.
create or replace function "better_supabase"."list_eval_items"(dataset uuid, pending_run uuid default null, after uuid default null, max_rows integer default 100)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', p."id", 'dataset_id', p."dataset_id", 'input', p."input", 'expected', p."expected", 'metadata', p."metadata", 'source_chat_id', p."source_chat_id", 'source_message_id', p."source_message_id", 'split', p."split", 'created_at', p."created_at") order by p."id"), '[]'::jsonb)
    from (
      select x.* from "better_supabase"."eval_items" x
      where x."dataset_id" = list_eval_items.dataset
        and (list_eval_items.after is null or x."id" > list_eval_items.after)
        and (list_eval_items.pending_run is null or (
          x."split" = (select y."split" from "better_supabase"."eval_runs" y where y."id" = list_eval_items.pending_run)
          and not exists (
            select 1 from "better_supabase"."eval_results" y where y."run_id" = list_eval_items.pending_run and y."item_id" = x."id"
          )
        ))
      order by x."id"
      limit least(greatest(coalesce(list_eval_items.max_rows, 100), 1), 1000)
    ) p
  );
end;
$$;
revoke execute on function "better_supabase"."list_eval_items"(uuid, uuid, uuid, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."list_eval_items"(uuid, uuid, uuid, integer) to service_role;

-- Starts a run of a dataset against one prompt version and model. config
-- holds what else decides the output (provider, temperature, topP,
-- maxOutputTokens, seed), so a compare can tell runs apart. scorers describes
-- the scorers the run uses and is kept with it, with a hash compare checks. An
-- llm_judge scorer needs a judgeModel other than the model under test, since a
-- model never grades itself. split is the part of the dataset the run covers.
-- calibration refuses an llm_judge scorer whose latest calibration is below its
-- minAgreementBps or has fewer labels than its minItems (20 without one).

create or replace function "better_supabase"."create_eval_run"(dataset uuid, prompt_name text, prompt_version integer, model text, scorers jsonb default '[]'::jsonb, config jsonb default '{}'::jsonb, split text default 'main', calibration jsonb default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_dataset "better_supabase"."eval_datasets"%rowtype;
  v_row "better_supabase"."eval_runs"%rowtype;
  v_scorers jsonb := coalesce(create_eval_run.scorers, '[]'::jsonb);
  v_config jsonb := coalesce(create_eval_run.config, '{}'::jsonb);
begin
  select x.* into v_dataset from "better_supabase"."eval_datasets" x where x."id" = create_eval_run.dataset;
  if not found then
    raise exception 'No eval dataset %', create_eval_run.dataset using errcode = 'P0002', hint = 'AI_EVAL_DATASET_NOT_FOUND';
  end if;
  if jsonb_typeof(v_scorers) <> 'array' or jsonb_typeof(v_config) <> 'object' then
    raise exception 'scorers must be a JSON array and config a JSON object' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  if exists (
    select 1 from jsonb_array_elements(v_scorers) e
    where e.value ->> 'kind' = 'llm_judge' and coalesce(e.value ->> 'judgeModel', '') = ''
  ) then
    raise exception 'An llm_judge scorer needs a judgeModel' using errcode = '22023', hint = 'AI_EVAL_JUDGE_INVALID';
  end if;
  if exists (
    select 1 from jsonb_array_elements(v_scorers) e
    where e.value ->> 'kind' = 'llm_judge' and e.value ->> 'judgeModel' = create_eval_run.model
  ) then
    raise exception 'The judge model % is the model under test', create_eval_run.model using errcode = '22023', hint = 'AI_EVAL_JUDGE_INVALID';
  end if;
  if coalesce(create_eval_run.split, 'main') not in ('main', 'holdout') then
    raise exception 'split must be main or holdout' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  if create_eval_run.calibration is not null then
    if jsonb_typeof(create_eval_run.calibration) <> 'object' or jsonb_typeof(create_eval_run.calibration -> 'minAgreementBps') is distinct from 'number' then
      raise exception 'calibration needs a minAgreementBps' using errcode = '22023', hint = 'AI_EVAL_INVALID';
    end if;
    if exists (
      select 1 from jsonb_array_elements(v_scorers) e
      where e.value ->> 'kind' = 'llm_judge' and not exists (
        select 1 from (
          select k."agreement_bps" as agreement, k."items" as labelled
          from "better_supabase"."eval_calibrations" k
          where k."scorer_hash" = encode(extensions.digest(e.value::text, 'sha256'), 'hex')
            and (k."tenant_id" is null or k."tenant_id" = v_dataset."tenant_id")
          order by k."created_at" desc limit 1
        ) latest
        where latest.agreement >= (create_eval_run.calibration ->> 'minAgreementBps')::numeric
          and latest.labelled >= coalesce((create_eval_run.calibration ->> 'minItems')::numeric, 20)
      )
    ) then
      raise exception 'An llm_judge scorer has no calibration that meets the requirement' using errcode = '22023', hint = 'AI_EVAL_JUDGE_UNCALIBRATED';
    end if;
  end if;
  insert into "better_supabase"."eval_runs" ("dataset_id", "tenant_id", "prompt_name", "prompt_version", "model", "config", "scorers", "scorer_hash", "split")
  values (create_eval_run.dataset, v_dataset."tenant_id", create_eval_run.prompt_name, create_eval_run.prompt_version, create_eval_run.model, v_config, v_scorers, encode(extensions.digest(v_scorers::text, 'sha256'), 'hex'), coalesce(create_eval_run.split, 'main'))
  returning * into v_row;
  return jsonb_build_object('id', v_row."id", 'dataset_id', v_row."dataset_id", 'tenant_id', v_row."tenant_id", 'prompt_name', v_row."prompt_name", 'prompt_version', v_row."prompt_version", 'model', v_row."model", 'config', v_row."config", 'scorers', v_row."scorers", 'scorer_hash', v_row."scorer_hash", 'split', v_row."split", 'status', v_row."status", 'summary', v_row."summary", 'created_at', v_row."created_at", 'finished_at', v_row."finished_at");
end;
$$;
revoke execute on function "better_supabase"."create_eval_run"(uuid, text, integer, text, jsonb, jsonb, text, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."create_eval_run"(uuid, text, integer, text, jsonb, jsonb, text, jsonb) to service_role;

-- Stores the output and scores of one item in a running run, replacing an
-- earlier result so a retried job is safe. scores maps a scorer name to
-- { score, passed, reason }; the result passes when there is no error and
-- every scorer passed.
create or replace function "better_supabase"."record_eval_result"(run uuid, item uuid, output text default null, scores jsonb default '{}'::jsonb, error text default null, latency_ms integer default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_run "better_supabase"."eval_runs"%rowtype;
  v_row "better_supabase"."eval_results"%rowtype;
  v_scores jsonb := coalesce(record_eval_result.scores, '{}'::jsonb);
begin
  select x.* into v_run from "better_supabase"."eval_runs" x where x."id" = record_eval_result.run;
  if not found then
    raise exception 'No eval run %', record_eval_result.run using errcode = 'P0002', hint = 'AI_EVAL_RUN_NOT_FOUND';
  end if;
  if v_run."status" <> 'running' then
    raise exception 'Eval run % is closed', record_eval_result.run using errcode = '55000', hint = 'AI_EVAL_RUN_CLOSED';
  end if;
  if not exists (select 1 from "better_supabase"."eval_items" x where x."id" = record_eval_result.item and x."dataset_id" = v_run."dataset_id") then
    raise exception 'No eval item %', record_eval_result.item using errcode = 'P0002', hint = 'AI_EVAL_ITEM_NOT_FOUND';
  end if;
  if jsonb_typeof(v_scores) <> 'object' then
    raise exception 'scores must be a JSON object' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  insert into "better_supabase"."eval_results" ("run_id", "item_id", "output", "scores", "passed", "error", "latency_ms")
  values (record_eval_result.run, record_eval_result.item, record_eval_result.output, v_scores,
    record_eval_result.error is null and not exists (select 1 from jsonb_each(v_scores) e where (e.value ->> 'passed') is distinct from 'true'),
    record_eval_result.error, record_eval_result.latency_ms)
  on conflict ("run_id", "item_id") do update set
    "output" = excluded."output", "scores" = excluded."scores", "passed" = excluded."passed",
    "error" = excluded."error", "latency_ms" = excluded."latency_ms", "created_at" = now()
  returning * into v_row;
  return jsonb_build_object('run_id', v_row."run_id", 'item_id', v_row."item_id", 'output', v_row."output", 'scores', v_row."scores", 'passed', v_row."passed", 'error', v_row."error", 'latency_ms', v_row."latency_ms", 'created_at', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."record_eval_result"(uuid, uuid, text, jsonb, text, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."record_eval_result"(uuid, uuid, text, jsonb, text, integer) to service_role;

-- The totals of a run: results, passed, failed, errored, the pass rate and the
-- average score and pass rate per scorer.
create or replace function "better_supabase"."eval_run_summary"(run uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'total', count(*),
    'passed', count(*) filter (where x."passed"),
    'failed', count(*) filter (where not x."passed" and x."error" is null),
    'errored', count(*) filter (where x."error" is not null),
    'passRate', coalesce(round(avg(case when x."passed" then 1 else 0 end), 4), 0),
    'scorers', coalesce((
      select jsonb_object_agg(t.name, jsonb_build_object('avg', t.mean, 'passRate', t.rate))
      from (
        select e.key as name, round(avg((e.value ->> 'score')::numeric), 4) as mean,
          round(avg(case when (e.value ->> 'passed') = 'true' then 1 else 0 end), 4) as rate
        from "better_supabase"."eval_results" y, jsonb_each(y."scores") e
        where y."run_id" = eval_run_summary.run
        group by e.key
      ) t
    ), '{}'::jsonb)
  )
  from "better_supabase"."eval_results" x where x."run_id" = eval_run_summary.run;
$$;
revoke execute on function "better_supabase"."eval_run_summary"(uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."eval_run_summary"(uuid) to service_role;

-- Closes a running run (completed, failed or cancelled) and stores its summary.
create or replace function "better_supabase"."finish_eval_run"(run uuid, status text default 'completed')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."eval_runs"%rowtype;
begin
  if finish_eval_run.status not in ('completed', 'failed', 'cancelled') then
    raise exception 'status must be completed, failed or cancelled' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  update "better_supabase"."eval_runs" x set "status" = finish_eval_run.status, "summary" = "better_supabase"."eval_run_summary"(finish_eval_run.run), "finished_at" = now()
  where x."id" = finish_eval_run.run and x."status" = 'running'
  returning * into v_row;
  if not found then
    select x.* into v_row from "better_supabase"."eval_runs" x where x."id" = finish_eval_run.run;
    if not found then
      raise exception 'No eval run %', finish_eval_run.run using errcode = 'P0002', hint = 'AI_EVAL_RUN_NOT_FOUND';
    end if;
  end if;
  return jsonb_build_object('id', v_row."id", 'dataset_id', v_row."dataset_id", 'tenant_id', v_row."tenant_id", 'prompt_name', v_row."prompt_name", 'prompt_version', v_row."prompt_version", 'model', v_row."model", 'config', v_row."config", 'scorers', v_row."scorers", 'scorer_hash', v_row."scorer_hash", 'split', v_row."split", 'status', v_row."status", 'summary', v_row."summary", 'created_at', v_row."created_at", 'finished_at', v_row."finished_at");
end;
$$;
revoke execute on function "better_supabase"."finish_eval_run"(uuid, text) from public, anon, authenticated;
grant execute on function "better_supabase"."finish_eval_run"(uuid, text) to service_role;

create or replace function "better_supabase"."get_eval_run"(run uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."eval_runs"%rowtype;
begin
  select x.* into v_row from "better_supabase"."eval_runs" x where x."id" = get_eval_run.run;
  if not found then
    return null;
  end if;
  return jsonb_build_object('id', v_row."id", 'dataset_id', v_row."dataset_id", 'tenant_id', v_row."tenant_id", 'prompt_name', v_row."prompt_name", 'prompt_version', v_row."prompt_version", 'model', v_row."model", 'config', v_row."config", 'scorers', v_row."scorers", 'scorer_hash', v_row."scorer_hash", 'split', v_row."split", 'status', v_row."status", 'summary', v_row."summary", 'created_at', v_row."created_at", 'finished_at', v_row."finished_at");
end;
$$;
revoke execute on function "better_supabase"."get_eval_run"(uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."get_eval_run"(uuid) to service_role;

-- The runs of a dataset, newest first.
create or replace function "better_supabase"."list_eval_runs"(dataset uuid, max_rows integer default 50)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', p."id", 'dataset_id', p."dataset_id", 'tenant_id', p."tenant_id", 'prompt_name', p."prompt_name", 'prompt_version', p."prompt_version", 'model', p."model", 'config', p."config", 'scorers', p."scorers", 'scorer_hash', p."scorer_hash", 'split', p."split", 'status', p."status", 'summary', p."summary", 'created_at', p."created_at", 'finished_at', p."finished_at") order by p."created_at" desc), '[]'::jsonb)
    from (
      select x.* from "better_supabase"."eval_runs" x where x."dataset_id" = list_eval_runs.dataset
      order by x."created_at" desc limit least(greatest(coalesce(list_eval_runs.max_rows, 100), 1), 1000)
    ) p
  );
end;
$$;
revoke execute on function "better_supabase"."list_eval_runs"(uuid, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."list_eval_runs"(uuid, integer) to service_role;

-- The results of a run in item order after the given item, optionally only
-- the ones that did not pass.
create or replace function "better_supabase"."list_eval_results"(run uuid, only_failed boolean default false, after uuid default null, max_rows integer default 100)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  return (
    select coalesce(jsonb_agg(jsonb_build_object('run_id', p."run_id", 'item_id', p."item_id", 'output', p."output", 'scores', p."scores", 'passed', p."passed", 'error', p."error", 'latency_ms', p."latency_ms", 'created_at', p."created_at") order by p."item_id"), '[]'::jsonb)
    from (
      select x.* from "better_supabase"."eval_results" x
      where x."run_id" = list_eval_results.run
        and (not coalesce(list_eval_results.only_failed, false) or not x."passed")
        and (list_eval_results.after is null or x."item_id" > list_eval_results.after)
      order by x."item_id" limit least(greatest(coalesce(list_eval_results.max_rows, 100), 1), 1000)
    ) p
  );
end;
$$;
revoke execute on function "better_supabase"."list_eval_results"(uuid, boolean, uuid, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."list_eval_results"(uuid, boolean, uuid, integer) to service_role;

-- Compares two runs of the same dataset. An item regressed when the base run
-- passed it and the candidate did not, or, with score_drop, when its average
-- score fell by more than that. It improved on the reverse. Items only one run
-- has a result for count as missing. Runs compare only under the same sampling
-- (temperature, topP, maxOutputTokens, seed), split and scorers: a
-- difference is refused unless allow_mismatch is true, and mismatches names
-- each one either way. The model and provider may differ, since that is what
-- a compare usually tests.

create or replace function "better_supabase"."compare_eval_runs"(base uuid, candidate uuid, score_drop numeric default null, allow_mismatch boolean default false)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_base "better_supabase"."eval_runs"%rowtype;
  v_candidate "better_supabase"."eval_runs"%rowtype;
  v_base_summary jsonb;
  v_candidate_summary jsonb;
  v_mismatches jsonb;
begin
  select x.* into v_base from "better_supabase"."eval_runs" x where x."id" = compare_eval_runs.base;
  if not found then
    raise exception 'No eval run %', compare_eval_runs.base using errcode = 'P0002', hint = 'AI_EVAL_RUN_NOT_FOUND';
  end if;
  select x.* into v_candidate from "better_supabase"."eval_runs" x where x."id" = compare_eval_runs.candidate;
  if not found then
    raise exception 'No eval run %', compare_eval_runs.candidate using errcode = 'P0002', hint = 'AI_EVAL_RUN_NOT_FOUND';
  end if;
  if v_base."dataset_id" <> v_candidate."dataset_id" then
    raise exception 'Runs belong to different datasets' using errcode = '22023', hint = 'AI_EVAL_RUN_MISMATCH';
  end if;
  select coalesce(jsonb_agg(k.key order by k.key), '[]'::jsonb) into v_mismatches
  from (
    select c.key from unnest(array['temperature', 'topP', 'maxOutputTokens', 'seed']) as c(key)
    where v_base."config" -> c.key is distinct from v_candidate."config" -> c.key
    union all
    select 'split' where v_base."split" <> v_candidate."split"
    union all
    select 'scorers'
    where coalesce(v_base."scorer_hash", encode(extensions.digest(v_base."scorers"::text, 'sha256'), 'hex'))
      is distinct from coalesce(v_candidate."scorer_hash", encode(extensions.digest(v_candidate."scorers"::text, 'sha256'), 'hex'))
  ) k;
  if jsonb_array_length(v_mismatches) > 0 and not coalesce(compare_eval_runs.allow_mismatch, false) then
    raise exception 'The runs differ in %; pass allow_mismatch to compare them anyway', v_mismatches::text using errcode = '22023', hint = 'AI_EVAL_RUN_MISMATCH';
  end if;
  v_base_summary := "better_supabase"."eval_run_summary"(compare_eval_runs.base);
  v_candidate_summary := "better_supabase"."eval_run_summary"(compare_eval_runs.candidate);
  return (
    with joined as materialized (
      select coalesce(b."item_id", c."item_id") as item,
        b."passed" as base_passed, c."passed" as candidate_passed,
        (select avg((e.value ->> 'score')::numeric) from jsonb_each(b."scores") e) as base_score, (select avg((e.value ->> 'score')::numeric) from jsonb_each(c."scores") e) as candidate_score,
        b."output" as base_output, c."output" as candidate_output
      from (select * from "better_supabase"."eval_results" where "run_id" = compare_eval_runs.base) b
      full join (select * from "better_supabase"."eval_results" where "run_id" = compare_eval_runs.candidate) c on c."item_id" = b."item_id"
    ), tagged as (
      select j.*, case
        when j.base_passed is null or j.candidate_passed is null then 'missing'
        when j.base_passed and not j.candidate_passed then 'regression'
        when not j.base_passed and j.candidate_passed then 'improvement'
        when compare_eval_runs.score_drop is not null and j.base_score - j.candidate_score > compare_eval_runs.score_drop then 'regression'
        when compare_eval_runs.score_drop is not null and j.candidate_score - j.base_score > compare_eval_runs.score_drop then 'improvement'
        else 'unchanged' end as kind
      from joined j
    )
    select jsonb_build_object(
      'base', v_base_summary,
      'candidate', v_candidate_summary,
      'mismatches', v_mismatches,
      'pass_rate_delta', round(coalesce((v_candidate_summary ->> 'passRate')::numeric, 0) - coalesce((v_base_summary ->> 'passRate')::numeric, 0), 4),
      'regressions', coalesce(jsonb_agg(jsonb_build_object('item_id', t.item, 'base_score', t.base_score, 'candidate_score', t.candidate_score, 'base_output', t.base_output, 'candidate_output', t.candidate_output) order by t.item) filter (where t.kind = 'regression'), '[]'::jsonb),
      'improvements', coalesce(jsonb_agg(jsonb_build_object('item_id', t.item, 'base_score', t.base_score, 'candidate_score', t.candidate_score) order by t.item) filter (where t.kind = 'improvement'), '[]'::jsonb),
      'unchanged', count(*) filter (where t.kind = 'unchanged'),
      'missing', count(*) filter (where t.kind = 'missing')
    )
    from tagged t
  );
end;
$$;
revoke execute on function "better_supabase"."compare_eval_runs"(uuid, uuid, numeric, boolean) from public, anon, authenticated;
grant execute on function "better_supabase"."compare_eval_runs"(uuid, uuid, numeric, boolean) to service_role;

-- How well a scorer agrees with people, one row per check. scorer_hash is the
-- hash of the whole scorer description, so a changed rubric, threshold or judge
-- model starts without one.
-- better_supabase.eval_calibrations is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."eval_calibrations" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."eval_calibrations" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."eval_calibrations" add column if not exists "scorer" jsonb constraint bsb_eval_calibrations_scorer_check check (jsonb_typeof("scorer") = 'object');
alter table "better_supabase"."eval_calibrations" add column if not exists "scorer_hash" text;
alter table "better_supabase"."eval_calibrations" add column if not exists "items" integer constraint bsb_eval_calibrations_items_check check ("items" >= 1);
alter table "better_supabase"."eval_calibrations" add column if not exists "agreed" integer constraint bsb_eval_calibrations_check check ("agreed" >= 0 and "agreed" <= "items");
alter table "better_supabase"."eval_calibrations" add column if not exists "false_passes" integer constraint bsb_eval_calibrations_false_passes_check check ("false_passes" >= 0);
alter table "better_supabase"."eval_calibrations" add column if not exists "false_fails" integer constraint bsb_eval_calibrations_false_fails_check check ("false_fails" >= 0);
alter table "better_supabase"."eval_calibrations" add column if not exists "agreement_bps" integer constraint bsb_eval_calibrations_agreement_bps_check check ("agreement_bps" >= 0 and "agreement_bps" <= 10000);
alter table "better_supabase"."eval_calibrations" add column if not exists "created_at" timestamptz not null default now();
create index if not exists "eval_calibrations_id_idx" on "better_supabase"."eval_calibrations" ("id");
create index if not exists "eval_calibrations_scorer_idx" on "better_supabase"."eval_calibrations" ("tenant_id", "scorer_hash", "created_at" desc);
alter table "better_supabase"."eval_calibrations" enable row level security;
grant all on "better_supabase"."eval_calibrations" to service_role;

-- A monitor scores sample_bps of the finished ai-chat runs. It keeps no prompt
-- and no answer: the run holds those, under that chat's own access and
-- retention.
-- better_supabase.eval_monitors is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."eval_monitors" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."eval_monitors" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."eval_monitors" add column if not exists "name" text constraint bsb_eval_monitors_name_check check ("name" ~ '^[a-z0-9][a-z0-9_.:/-]{0,127}$');
alter table "better_supabase"."eval_monitors" add column if not exists "agent_id" text;
alter table "better_supabase"."eval_monitors" add column if not exists "sample_bps" integer constraint bsb_eval_monitors_sample_bps_check check ("sample_bps" >= 1 and "sample_bps" <= 10000);
alter table "better_supabase"."eval_monitors" add column if not exists "scorers" jsonb constraint bsb_eval_monitors_scorers_check check (jsonb_typeof("scorers") = 'array');
alter table "better_supabase"."eval_monitors" add column if not exists "alert_below_bps" integer constraint bsb_eval_monitors_alert_below_bps_check check ("alert_below_bps" >= 1 and "alert_below_bps" <= 10000);
alter table "better_supabase"."eval_monitors" add column if not exists "window_size" integer not null default 100 constraint bsb_eval_monitors_window_size_check check ("window_size" >= 20 and "window_size" <= 1000);
alter table "better_supabase"."eval_monitors" add column if not exists "enabled" boolean not null default true;
alter table "better_supabase"."eval_monitors" add column if not exists "notified_status" text not null default 'ok' constraint bsb_eval_monitors_notified_status_check check ("notified_status" in ('ok', 'failing'));
alter table "better_supabase"."eval_monitors" add column if not exists "created_at" timestamptz not null default now();
create index if not exists "eval_monitors_id_idx" on "better_supabase"."eval_monitors" ("id");
create unique index if not exists "bsb_eval_monitors_key" on "better_supabase"."eval_monitors" ((coalesce("tenant_id"::text, '')), "name");
create index if not exists "eval_monitors_tenant_idx" on "better_supabase"."eval_monitors" ("tenant_id");
alter table "better_supabase"."eval_monitors" enable row level security;
grant all on "better_supabase"."eval_monitors" to service_role;

-- better_supabase.eval_monitor_scores is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."eval_monitor_scores" add column if not exists "monitor_id" uuid references "better_supabase"."eval_monitors" ("id") on delete cascade;
alter table "better_supabase"."eval_monitor_scores" add column if not exists "run_id" uuid;
alter table "better_supabase"."eval_monitor_scores" add column if not exists "scores" jsonb not null default '{}'::jsonb constraint bsb_eval_monitor_scores_scores_check check (jsonb_typeof("scores") = 'object');
alter table "better_supabase"."eval_monitor_scores" add column if not exists "passed" boolean;
alter table "better_supabase"."eval_monitor_scores" add column if not exists "error" text;
alter table "better_supabase"."eval_monitor_scores" add column if not exists "created_at" timestamptz not null default now();
create index if not exists "eval_monitor_scores_recent_idx" on "better_supabase"."eval_monitor_scores" ("monitor_id", "created_at" desc);
alter table "better_supabase"."eval_monitor_scores" enable row level security;
grant all on "better_supabase"."eval_monitor_scores" to service_role;

-- Stores how a scorer did against human labels. labels is an array of objects
-- with expected (the person's verdict) and actual (the scorer's).
create or replace function "better_supabase"."record_eval_calibration"(scorer jsonb, labels jsonb, tenant uuid default null)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."eval_calibrations"%rowtype;
  v_items integer;
  v_false_passes integer;
  v_false_fails integer;
begin
  if jsonb_typeof(record_eval_calibration.scorer) is distinct from 'object' or jsonb_typeof(record_eval_calibration.labels) is distinct from 'array' then
    raise exception 'scorer must be a JSON object and labels a JSON array' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  if exists (
    select 1 from jsonb_array_elements(record_eval_calibration.labels) e
    where jsonb_typeof(e.value -> 'expected') is distinct from 'boolean' or jsonb_typeof(e.value -> 'actual') is distinct from 'boolean'
  ) or jsonb_array_length(record_eval_calibration.labels) = 0 then
    raise exception 'every label needs an expected and an actual verdict' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  select count(*),
    count(*) filter (where e.value -> 'actual' = 'true'::jsonb and e.value -> 'expected' = 'false'::jsonb),
    count(*) filter (where e.value -> 'actual' = 'false'::jsonb and e.value -> 'expected' = 'true'::jsonb)
  into v_items, v_false_passes, v_false_fails
  from jsonb_array_elements(record_eval_calibration.labels) e;
  insert into "better_supabase"."eval_calibrations" ("tenant_id", "scorer", "scorer_hash", "items", "agreed", "false_passes", "false_fails", "agreement_bps")
  values (record_eval_calibration.tenant, record_eval_calibration.scorer, encode(extensions.digest(record_eval_calibration.scorer::text, 'sha256'), 'hex'),
    v_items, v_items - v_false_passes - v_false_fails, v_false_passes, v_false_fails,
    floor((v_items - v_false_passes - v_false_fails) * 10000.0 / v_items)::integer)
  returning * into v_row;
  return jsonb_build_object('id', v_row."id", 'tenant_id', v_row."tenant_id", 'scorer', v_row."scorer", 'scorer_hash', v_row."scorer_hash", 'items', v_row."items", 'agreed', v_row."agreed", 'false_passes', v_row."false_passes", 'false_fails', v_row."false_fails", 'agreement_bps', v_row."agreement_bps", 'created_at', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."record_eval_calibration"(jsonb, jsonb, uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."record_eval_calibration"(jsonb, jsonb, uuid) to service_role;

-- The latest calibration of exactly this scorer that a tenant may use: its own
-- or the system's. Null when there is none.
create or replace function "better_supabase"."get_eval_calibration"(scorer jsonb, tenant uuid default null)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."eval_calibrations"%rowtype;
begin
  select x.* into v_row from "better_supabase"."eval_calibrations" x
  where x."scorer_hash" = encode(extensions.digest(get_eval_calibration.scorer::text, 'sha256'), 'hex')
    and (x."tenant_id" is null or x."tenant_id" = get_eval_calibration.tenant)
  order by x."created_at" desc limit 1;
  if not found then
    return null;
  end if;
  return jsonb_build_object('id', v_row."id", 'tenant_id', v_row."tenant_id", 'scorer', v_row."scorer", 'scorer_hash', v_row."scorer_hash", 'items', v_row."items", 'agreed', v_row."agreed", 'false_passes', v_row."false_passes", 'false_fails', v_row."false_fails", 'agreement_bps', v_row."agreement_bps", 'created_at', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."get_eval_calibration"(jsonb, uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."get_eval_calibration"(jsonb, uuid) to service_role;

-- Creates a monitor for a tenant's runs (every tenant's without one), or
-- changes the one with that name. A new threshold or scorer keeps its scores.
create or replace function "better_supabase"."upsert_eval_monitor"(name text, sample_bps integer, scorers jsonb, tenant uuid default null, agent text default null, alert_below_bps integer default null, window_size integer default 100, enabled boolean default true, calibration jsonb default null)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."eval_monitors"%rowtype;
begin
  if jsonb_typeof(upsert_eval_monitor.scorers) is distinct from 'array' or jsonb_array_length(upsert_eval_monitor.scorers) = 0 then
    raise exception 'scorers must be a JSON array with a scorer' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  if exists (
    select 1 from jsonb_array_elements(upsert_eval_monitor.scorers) e
    where e.value ->> 'kind' = 'llm_judge' and coalesce(e.value ->> 'judgeModel', '') = ''
  ) then
    raise exception 'An llm_judge scorer needs a judgeModel' using errcode = '22023', hint = 'AI_EVAL_JUDGE_INVALID';
  end if;
  if upsert_eval_monitor.calibration is not null then
    if jsonb_typeof(upsert_eval_monitor.calibration) <> 'object' or jsonb_typeof(upsert_eval_monitor.calibration -> 'minAgreementBps') is distinct from 'number' then
      raise exception 'calibration needs a minAgreementBps' using errcode = '22023', hint = 'AI_EVAL_INVALID';
    end if;
    if exists (
      select 1 from jsonb_array_elements(upsert_eval_monitor.scorers) e
      where e.value ->> 'kind' = 'llm_judge' and not exists (
        select 1 from (
          select k."agreement_bps" as agreement, k."items" as labelled
          from "better_supabase"."eval_calibrations" k
          where k."scorer_hash" = encode(extensions.digest(e.value::text, 'sha256'), 'hex')
            and (k."tenant_id" is null or k."tenant_id" = upsert_eval_monitor.tenant)
          order by k."created_at" desc limit 1
        ) latest
        where latest.agreement >= (upsert_eval_monitor.calibration ->> 'minAgreementBps')::numeric
          and latest.labelled >= coalesce((upsert_eval_monitor.calibration ->> 'minItems')::numeric, 20)
      )
    ) then
      raise exception 'An llm_judge scorer has no calibration that meets the requirement' using errcode = '22023', hint = 'AI_EVAL_JUDGE_UNCALIBRATED';
    end if;
  end if;
  insert into "better_supabase"."eval_monitors" ("tenant_id", "name", "agent_id", "sample_bps", "scorers", "alert_below_bps", "window_size", "enabled")
  values (upsert_eval_monitor.tenant, upsert_eval_monitor.name, upsert_eval_monitor.agent, upsert_eval_monitor.sample_bps, upsert_eval_monitor.scorers, upsert_eval_monitor.alert_below_bps, coalesce(upsert_eval_monitor.window_size, 100), coalesce(upsert_eval_monitor.enabled, true))
  on conflict ((coalesce("tenant_id"::text, '')), "name") do update set
    "agent_id" = excluded."agent_id", "sample_bps" = excluded."sample_bps", "scorers" = excluded."scorers",
    "alert_below_bps" = excluded."alert_below_bps", "window_size" = excluded."window_size", "enabled" = excluded."enabled"
  returning * into v_row;
  return jsonb_build_object('id', v_row."id", 'tenant_id', v_row."tenant_id", 'name', v_row."name", 'agent_id', v_row."agent_id", 'sample_bps', v_row."sample_bps", 'scorers', v_row."scorers", 'alert_below_bps', v_row."alert_below_bps", 'window_size', v_row."window_size", 'enabled', v_row."enabled", 'notified_status', v_row."notified_status", 'created_at', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."upsert_eval_monitor"(text, integer, jsonb, uuid, text, integer, integer, boolean, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."upsert_eval_monitor"(text, integer, jsonb, uuid, text, integer, integer, boolean, jsonb) to service_role;

create or replace function "better_supabase"."get_eval_monitor"(monitor uuid)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."eval_monitors"%rowtype;
begin
  select x.* into v_row from "better_supabase"."eval_monitors" x where x."id" = get_eval_monitor.monitor;
  if not found then
    return null;
  end if;
  return jsonb_build_object('id', v_row."id", 'tenant_id', v_row."tenant_id", 'name', v_row."name", 'agent_id', v_row."agent_id", 'sample_bps', v_row."sample_bps", 'scorers', v_row."scorers", 'alert_below_bps', v_row."alert_below_bps", 'window_size', v_row."window_size", 'enabled', v_row."enabled", 'notified_status', v_row."notified_status", 'created_at', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."get_eval_monitor"(uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."get_eval_monitor"(uuid) to service_role;

-- A tenant's monitors (the system's without one), by name.
create or replace function "better_supabase"."list_eval_monitors"(tenant uuid default null, max_rows integer default 200)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_column
begin
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', p."id", 'tenant_id', p."tenant_id", 'name', p."name", 'agent_id', p."agent_id", 'sample_bps', p."sample_bps", 'scorers', p."scorers", 'alert_below_bps', p."alert_below_bps", 'window_size', p."window_size", 'enabled', p."enabled", 'notified_status', p."notified_status", 'created_at', p."created_at") order by p."name", p."id"), '[]'::jsonb)
    from (
      select x.* from "better_supabase"."eval_monitors" x
      where coalesce(x."tenant_id"::text, '') = coalesce(list_eval_monitors.tenant::text, '')
      order by x."name", x."id"
      limit least(greatest(coalesce(list_eval_monitors.max_rows, 200), 1), 1000)
    ) p
  );
end;
$$;
revoke execute on function "better_supabase"."list_eval_monitors"(uuid, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."list_eval_monitors"(uuid, integer) to service_role;

-- Needs the ai-chat block with the parent of each message.
create or replace function "better_supabase"."list_eval_monitor_samples"(monitor uuid, max_rows integer default 50)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
begin
  raise exception 'list_eval_monitor_samples needs the ai-chat block' using errcode = '55000', hint = 'AI_EVAL_MONITOR_UNAVAILABLE';
end;
$$;
revoke execute on function "better_supabase"."list_eval_monitor_samples"(uuid, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."list_eval_monitor_samples"(uuid, integer) to service_role;

-- Stores the scores of one run. A retry replaces them. The run passes when
-- there is no error and every scorer passed.
create or replace function "better_supabase"."record_eval_monitor_score"(monitor uuid, run uuid, scores jsonb default '{}'::jsonb, error text default null)
returns void
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_scores jsonb := coalesce(record_eval_monitor_score.scores, '{}'::jsonb);
begin
  if not exists (select 1 from "better_supabase"."eval_monitors" x where x."id" = record_eval_monitor_score.monitor) then
    raise exception 'No eval monitor %', record_eval_monitor_score.monitor using errcode = 'P0002', hint = 'AI_EVAL_MONITOR_NOT_FOUND';
  end if;
  if jsonb_typeof(v_scores) <> 'object' then
    raise exception 'scores must be a JSON object' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  insert into "better_supabase"."eval_monitor_scores" ("monitor_id", "run_id", "scores", "passed", "error")
  values (record_eval_monitor_score.monitor, record_eval_monitor_score.run, v_scores,
    record_eval_monitor_score.error is null and not exists (select 1 from jsonb_each(v_scores) e where (e.value ->> 'passed') is distinct from 'true'),
    record_eval_monitor_score.error)
  on conflict ("monitor_id", "run_id") do update set
    "scores" = excluded."scores", "passed" = excluded."passed", "error" = excluded."error";
end;
$$;
revoke execute on function "better_supabase"."record_eval_monitor_score"(uuid, uuid, jsonb, text) from public, anon, authenticated;
grant execute on function "better_supabase"."record_eval_monitor_score"(uuid, uuid, jsonb, text) to service_role;

-- The pass rate over a monitor's latest window_size scored runs. A run whose
-- scoring failed counts as errored and not toward the rate. status is pending
-- below 20 scores, failing under alert_below_bps and ok otherwise.
create or replace function "better_supabase"."get_eval_monitor_health"(monitor uuid)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_monitor "better_supabase"."eval_monitors"%rowtype;
  v_scored integer;
  v_passed integer;
  v_errored integer;
  v_rate integer;
begin
  select x.* into v_monitor from "better_supabase"."eval_monitors" x where x."id" = get_eval_monitor_health.monitor;
  if not found then
    raise exception 'No eval monitor %', get_eval_monitor_health.monitor using errcode = 'P0002', hint = 'AI_EVAL_MONITOR_NOT_FOUND';
  end if;
  select count(*) filter (where w."error" is null), count(*) filter (where w."passed"), count(*) filter (where w."error" is not null)
  into v_scored, v_passed, v_errored
  from (
    select x.* from "better_supabase"."eval_monitor_scores" x where x."monitor_id" = v_monitor."id"
    order by x."created_at" desc limit v_monitor."window_size"
  ) w;
  v_rate := case when v_scored > 0 then floor(v_passed * 10000.0 / v_scored)::integer end;
  return jsonb_build_object(
    'scored', v_scored,
    'passed', v_passed,
    'errored', v_errored,
    'pass_rate_bps', v_rate,
    'status', case
      when v_scored < 20 then 'pending'
      when v_monitor."alert_below_bps" is not null and v_rate < v_monitor."alert_below_bps" then 'failing'
      else 'ok' end,
    'notified_status', v_monitor."notified_status"
  );
end;
$$;
revoke execute on function "better_supabase"."get_eval_monitor_health"(uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."get_eval_monitor_health"(uuid) to service_role;

-- Records that people were told about a monitor's status, so a job that was
-- stopped before it could tell them tries again.
create or replace function "better_supabase"."acknowledge_eval_monitor_status"(monitor uuid, status text)
returns void
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
begin
  if acknowledge_eval_monitor_status.status not in ('ok', 'failing') then
    raise exception 'status must be ok or failing' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  update "better_supabase"."eval_monitors" x set "notified_status" = acknowledge_eval_monitor_status.status
  where x."id" = acknowledge_eval_monitor_status.monitor;
  if not found then
    raise exception 'No eval monitor %', acknowledge_eval_monitor_status.monitor using errcode = 'P0002', hint = 'AI_EVAL_MONITOR_NOT_FOUND';
  end if;
end;
$$;
revoke execute on function "better_supabase"."acknowledge_eval_monitor_status"(uuid, text) from public, anon, authenticated;
grant execute on function "better_supabase"."acknowledge_eval_monitor_status"(uuid, text) to service_role;

-- ==== over the app's tables: data supabase/better-supabase-data/900_better_supabase_182_ai_evals.sql
-- better-supabase module: ai-evals
-- @bsb-block-data ai-evals
-- @bsb-hash sha256:897a6593f7fe28e47e0970dc6530a04a5c0600f6d6d4131e3fcad3d00556f8be
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('ai-evals', 3, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== tenant column renamed: schema supabase/schemas/900_better_supabase_182_ai_evals.sql
-- better-supabase module: ai-evals
-- @bsb-block ai-evals@3 managed
-- @bsb-hash sha256:5d39f71099c17b766c1ad9c30e2b2a12f17c25220c71820df25c17f213bd5962
-- Evaluation datasets of inputs and expected outputs (imported or taken from rated ai-chat replies), runs against a prompt version and model, a score per scorer and item, and a regression compare between two runs. A judge is calibrated against human labels, and a monitor scores a sample of finished ai-chat runs. Only the service role reads and writes them.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Evaluation datasets and runs. A dataset holds items (an input and, when
-- known, the expected output); a run replays the items against one prompt
-- version and model and keeps a score per scorer for each item. Inputs and
-- outputs can hold user content, so only the service role reads and writes
-- them.
create table "better_supabase"."eval_datasets" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid,
  "name" text not null constraint bsb_eval_datasets_name_check check ("name" ~ '^[a-z0-9][a-z0-9_.:/-]{0,127}$'),
  "description" text constraint bsb_eval_datasets_description_check check (length("description") <= 2000),
  "created_at" timestamptz not null default now()
);
create unique index "bsb_eval_datasets_key" on "better_supabase"."eval_datasets" ((coalesce("org_id"::text, '')), "name");
alter table "better_supabase"."eval_datasets" enable row level security;
revoke all on "better_supabase"."eval_datasets" from public, anon, authenticated;
grant all on "better_supabase"."eval_datasets" to service_role;

create table "better_supabase"."eval_items" (
  "id" uuid primary key default gen_random_uuid(),
  "dataset_id" uuid not null references "better_supabase"."eval_datasets" ("id") on delete cascade,
  "input" jsonb not null,
  "expected" jsonb,
  "metadata" jsonb not null default '{}'::jsonb constraint bsb_eval_items_metadata_check check (jsonb_typeof("metadata") = 'object'),
  "source_chat_id" text,
  "source_message_id" text,
  "split" text not null default 'main' constraint bsb_eval_items_split_check check ("split" in ('main', 'holdout')),
  "created_at" timestamptz not null default now()
);
create index "eval_items_dataset_idx" on "better_supabase"."eval_items" ("dataset_id", "id");
create unique index "bsb_eval_items_source_key" on "better_supabase"."eval_items" ("dataset_id", "source_chat_id", "source_message_id") where "source_chat_id" is not null;
alter table "better_supabase"."eval_items" enable row level security;
revoke all on "better_supabase"."eval_items" from public, anon, authenticated;
grant all on "better_supabase"."eval_items" to service_role;

create table "better_supabase"."eval_runs" (
  "id" uuid primary key default gen_random_uuid(),
  "dataset_id" uuid not null references "better_supabase"."eval_datasets" ("id") on delete cascade,
  "org_id" uuid,
  "prompt_name" text not null,
  "prompt_version" integer not null constraint bsb_eval_runs_prompt_version_check check ("prompt_version" >= 1),
  "model" text not null,
  "config" jsonb not null default '{}'::jsonb constraint bsb_eval_runs_config_check check (jsonb_typeof("config") = 'object'),
  "scorers" jsonb not null default '[]'::jsonb constraint bsb_eval_runs_scorers_check check (jsonb_typeof("scorers") = 'array'),
  "scorer_hash" text,
  "split" text not null default 'main' constraint bsb_eval_runs_split_check check ("split" in ('main', 'holdout')),
  "status" text not null default 'running' constraint bsb_eval_runs_status_check check ("status" in ('running', 'completed', 'failed', 'cancelled')),
  "summary" jsonb,
  "created_at" timestamptz not null default now(),
  "finished_at" timestamptz
);
create index "eval_runs_dataset_idx" on "better_supabase"."eval_runs" ("dataset_id", "created_at" desc);
alter table "better_supabase"."eval_runs" enable row level security;
revoke all on "better_supabase"."eval_runs" from public, anon, authenticated;
grant all on "better_supabase"."eval_runs" to service_role;

create table "better_supabase"."eval_results" (
  "run_id" uuid not null references "better_supabase"."eval_runs" ("id") on delete cascade,
  "item_id" uuid not null references "better_supabase"."eval_items" ("id") on delete cascade,
  "output" text,
  "scores" jsonb not null default '{}'::jsonb constraint bsb_eval_results_scores_check check (jsonb_typeof("scores") = 'object'),
  "passed" boolean not null,
  "error" text,
  "latency_ms" integer constraint bsb_eval_results_latency_ms_check check ("latency_ms" >= 0),
  "created_at" timestamptz not null default now(),
  primary key ("run_id", "item_id")
);
create index "eval_results_item_idx" on "better_supabase"."eval_results" ("item_id");
alter table "better_supabase"."eval_results" enable row level security;
revoke all on "better_supabase"."eval_results" from public, anon, authenticated;
grant all on "better_supabase"."eval_results" to service_role;

-- Creates a dataset, or returns the one with that name for the tenant.
create or replace function "better_supabase"."create_eval_dataset"(name text, tenant uuid default null, description text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."eval_datasets"%rowtype;
begin
  insert into "better_supabase"."eval_datasets" ("org_id", "name", "description")
  values (create_eval_dataset.tenant, create_eval_dataset.name, create_eval_dataset.description)
  on conflict ((coalesce("org_id"::text, '')), "name") do update set
    "description" = coalesce(excluded."description", "better_supabase"."eval_datasets"."description")
  returning * into v_row;
  return jsonb_build_object('id', v_row."id", 'tenant_id', v_row."org_id", 'name', v_row."name", 'description', v_row."description", 'created_at', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."create_eval_dataset"(text, uuid, text) from public, anon, authenticated;
grant execute on function "better_supabase"."create_eval_dataset"(text, uuid, text) to service_role;

-- The dataset with that id, or null. The service role's caller compares its
-- tenant with the dataset's before it touches the items. It runs as invoker:
-- only the service role may call it, and the service role reads the table.
create or replace function "better_supabase"."get_eval_dataset"(dataset uuid)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."eval_datasets"%rowtype;
begin
  select x.* into v_row from "better_supabase"."eval_datasets" x where x."id" = get_eval_dataset.dataset;
  if not found then
    return null;
  end if;
  return jsonb_build_object('id', v_row."id", 'tenant_id', v_row."org_id", 'name', v_row."name", 'description', v_row."description", 'created_at', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."get_eval_dataset"(uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."get_eval_dataset"(uuid) to service_role;

-- One page of a tenant's datasets (the system's when tenant is null), in name
-- order, each with its item count, run count and the time of its latest run.
-- after is the last name of the previous page. It runs as invoker for the same
-- reason as get_eval_dataset.
create or replace function "better_supabase"."list_eval_datasets"(tenant uuid default null, after text default null, max_rows integer default 50)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_size integer := least(greatest(coalesce(list_eval_datasets.max_rows, 50), 1), 200);
  v_items jsonb;
  v_more boolean;
begin
  select coalesce(jsonb_agg(n.item order by n.name), '[]'::jsonb) into v_items
  from (
    select x."name" as name, jsonb_build_object('id', x."id", 'tenant_id', x."org_id", 'name', x."name", 'description', x."description", 'created_at', x."created_at") || jsonb_build_object(
      'item_count', (select count(*) from "better_supabase"."eval_items" i where i."dataset_id" = x."id"),
      'run_count', (select count(*) from "better_supabase"."eval_runs" r where r."dataset_id" = x."id"),
      'last_run_at', (select max(r."created_at") from "better_supabase"."eval_runs" r where r."dataset_id" = x."id")
    ) as item
    from "better_supabase"."eval_datasets" x
    where coalesce(x."org_id"::text, '') = coalesce(list_eval_datasets.tenant::text, '')
      and (list_eval_datasets.after is null or x."name" > list_eval_datasets.after)
    order by x."name"
    limit v_size + 1
  ) n;
  v_more := jsonb_array_length(v_items) > v_size;
  if v_more then
    v_items := v_items - v_size;
  end if;
  return jsonb_build_object(
    'items', v_items,
    'hasMore', v_more,
    'nextCursor', case when v_more then jsonb_build_array(v_items -> (v_size - 1) ->> 'name') else null end
  );
end;
$$;
revoke execute on function "better_supabase"."list_eval_datasets"(uuid, text, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."list_eval_datasets"(uuid, text, integer) to service_role;

-- A tenant's datasets (the system's when tenant is null) as a keyset page (ADR
-- 1077), by name, each with its item count, run count and latest run. filters
-- is { id (a uuid or a list), search (name), sort (name, createdAt,
-- lastRunAt), direction, facet, count, limit, after, paged, total,
-- totalCap }. It runs as invoker: only the service role calls it.
create or replace function "better_supabase"."page_eval_datasets"(tenant uuid default null, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_eval_datasets.filters, '{}'::jsonb);
  v_search text := case when nullif(trim(v_filters ->> 'search'), '') is null then null
    else '%' || replace(replace(replace(trim(v_filters ->> 'search'), '\', '\\'), '%', '\%'), '_', '\_') || '%' end;
  v_limit integer := least(greatest(coalesce((v_filters ->> 'limit')::integer, 50), 1), 200);
  v_after jsonb := v_filters -> 'after';
  v_paged boolean := coalesce((v_filters ->> 'paged')::boolean, false);
  v_total_cap integer := least(greatest(coalesce((v_filters ->> 'totalCap')::integer, 10000), 1), 100000);
  v_items jsonb;
  v_more boolean;
  v_next jsonb;
  v_total integer;
  v_sort text := nullif(v_filters ->> 'sort', '');
  v_dir text := nullif(v_filters ->> 'direction', '');
  v_facet text := nullif(v_filters ->> 'facet', '');
  v_count boolean := coalesce((v_filters ->> 'count')::boolean, false);
  v_result jsonb;
begin
  if exists (
      select 1
      from jsonb_array_elements_text(
        case
          when jsonb_typeof(v_filters -> 'id') = 'array' then v_filters -> 'id'
          when jsonb_typeof(v_filters -> 'id') in ('string', 'number') then jsonb_build_array(v_filters -> 'id')
          else '[]'::jsonb
        end
      ) s
      where s !~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$'
    ) then
    raise exception 'id is a uuid' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  if v_count then
    select count(*) into v_total from (
      select 1 from "better_supabase"."eval_datasets" x
      where coalesce(x."org_id"::text, '') = coalesce(page_eval_datasets.tenant::text, '')
        and (
      not (
        v_filters -> 'id' is not null
        and jsonb_typeof(v_filters -> 'id') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'id') = 'array'
          and jsonb_array_length(v_filters -> 'id') = 0
        )
      )
      or x."id" = any((case
        when jsonb_typeof(v_filters -> 'id') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'id'))
        else array[v_filters ->> 'id']
      end)::uuid[])
    )
        and (v_search is null or x."name" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('name', 'createdAt', 'lastRunAt') then
    raise exception 'sort is one of name, createdAt, lastRunAt' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."org_id", 'name', x."name", 'description', x."description", 'created_at', x."created_at") || jsonb_build_object(
      'item_count', (select count(*) from "better_supabase"."eval_items" i where i."dataset_id" = x."id"),
      'run_count', (select count(*) from "better_supabase"."eval_runs" y where y."dataset_id" = x."id"),
      'last_run_at', (select max(y."created_at") from "better_supabase"."eval_runs" y where y."dataset_id" = x."id")
    ) as j, jsonb_build_array((x."name")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."eval_datasets" x
      where coalesce(x."org_id"::text, '') = coalesce(page_eval_datasets.tenant::text, '')
        and (
      not (
        v_filters -> 'id' is not null
        and jsonb_typeof(v_filters -> 'id') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'id') = 'array'
          and jsonb_array_length(v_filters -> 'id') = 0
        )
      )
      or x."id" = any((case
        when jsonb_typeof(v_filters -> 'id') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'id'))
        else array[v_filters ->> 'id']
      end)::uuid[])
    )
        and (v_search is null or x."name" ilike v_search)
        and (v_after is null or (x."name", x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by x."name" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."org_id", 'name', x."name", 'description', x."description", 'created_at', x."created_at") || jsonb_build_object(
      'item_count', (select count(*) from "better_supabase"."eval_items" i where i."dataset_id" = x."id"),
      'run_count', (select count(*) from "better_supabase"."eval_runs" y where y."dataset_id" = x."id"),
      'last_run_at', (select max(y."created_at") from "better_supabase"."eval_runs" y where y."dataset_id" = x."id")
    ) as j, jsonb_build_array((x."name")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."eval_datasets" x
      where coalesce(x."org_id"::text, '') = coalesce(page_eval_datasets.tenant::text, '')
        and (
      not (
        v_filters -> 'id' is not null
        and jsonb_typeof(v_filters -> 'id') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'id') = 'array'
          and jsonb_array_length(v_filters -> 'id') = 0
        )
      )
      or x."id" = any((case
        when jsonb_typeof(v_filters -> 'id') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'id'))
        else array[v_filters ->> 'id']
      end)::uuid[])
    )
        and (v_search is null or x."name" ilike v_search)
        and (v_after is null or (
          x."name" <= (v_after ->> 0)::text
          and (
            (x."name" < (v_after ->> 0)::text)
            or (x."name" = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."name" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."org_id", 'name', x."name", 'description', x."description", 'created_at', x."created_at") || jsonb_build_object(
      'item_count', (select count(*) from "better_supabase"."eval_items" i where i."dataset_id" = x."id"),
      'run_count', (select count(*) from "better_supabase"."eval_runs" y where y."dataset_id" = x."id"),
      'last_run_at', (select max(y."created_at") from "better_supabase"."eval_runs" y where y."dataset_id" = x."id")
    ) as j, jsonb_build_array((x."name")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."eval_datasets" x
      where coalesce(x."org_id"::text, '') = coalesce(page_eval_datasets.tenant::text, '')
        and (
      not (
        v_filters -> 'id' is not null
        and jsonb_typeof(v_filters -> 'id') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'id') = 'array'
          and jsonb_array_length(v_filters -> 'id') = 0
        )
      )
      or x."id" = any((case
        when jsonb_typeof(v_filters -> 'id') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'id'))
        else array[v_filters ->> 'id']
      end)::uuid[])
    )
        and (v_search is null or x."name" ilike v_search)
        and (v_after is null or (x."name", x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by x."name" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."org_id", 'name', x."name", 'description', x."description", 'created_at', x."created_at") || jsonb_build_object(
      'item_count', (select count(*) from "better_supabase"."eval_items" i where i."dataset_id" = x."id"),
      'run_count', (select count(*) from "better_supabase"."eval_runs" y where y."dataset_id" = x."id"),
      'last_run_at', (select max(y."created_at") from "better_supabase"."eval_runs" y where y."dataset_id" = x."id")
    ) as j, jsonb_build_array((x."name")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."eval_datasets" x
      where coalesce(x."org_id"::text, '') = coalesce(page_eval_datasets.tenant::text, '')
        and (
      not (
        v_filters -> 'id' is not null
        and jsonb_typeof(v_filters -> 'id') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'id') = 'array'
          and jsonb_array_length(v_filters -> 'id') = 0
        )
      )
      or x."id" = any((case
        when jsonb_typeof(v_filters -> 'id') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'id'))
        else array[v_filters ->> 'id']
      end)::uuid[])
    )
        and (v_search is null or x."name" ilike v_search)
        and (v_after is null or (
          x."name" <= (v_after ->> 0)::text
          and (
            (x."name" < (v_after ->> 0)::text)
            or (x."name" = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."name" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."org_id", 'name', x."name", 'description', x."description", 'created_at', x."created_at") || jsonb_build_object(
      'item_count', (select count(*) from "better_supabase"."eval_items" i where i."dataset_id" = x."id"),
      'run_count', (select count(*) from "better_supabase"."eval_runs" y where y."dataset_id" = x."id"),
      'last_run_at', (select max(y."created_at") from "better_supabase"."eval_runs" y where y."dataset_id" = x."id")
    ) as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."eval_datasets" x
      where coalesce(x."org_id"::text, '') = coalesce(page_eval_datasets.tenant::text, '')
        and (
      not (
        v_filters -> 'id' is not null
        and jsonb_typeof(v_filters -> 'id') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'id') = 'array'
          and jsonb_array_length(v_filters -> 'id') = 0
        )
      )
      or x."id" = any((case
        when jsonb_typeof(v_filters -> 'id') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'id'))
        else array[v_filters ->> 'id']
      end)::uuid[])
    )
        and (v_search is null or x."name" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."org_id", 'name', x."name", 'description', x."description", 'created_at', x."created_at") || jsonb_build_object(
      'item_count', (select count(*) from "better_supabase"."eval_items" i where i."dataset_id" = x."id"),
      'run_count', (select count(*) from "better_supabase"."eval_runs" y where y."dataset_id" = x."id"),
      'last_run_at', (select max(y."created_at") from "better_supabase"."eval_runs" y where y."dataset_id" = x."id")
    ) as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."eval_datasets" x
      where coalesce(x."org_id"::text, '') = coalesce(page_eval_datasets.tenant::text, '')
        and (
      not (
        v_filters -> 'id' is not null
        and jsonb_typeof(v_filters -> 'id') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'id') = 'array'
          and jsonb_array_length(v_filters -> 'id') = 0
        )
      )
      or x."id" = any((case
        when jsonb_typeof(v_filters -> 'id') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'id'))
        else array[v_filters ->> 'id']
      end)::uuid[])
    )
        and (v_search is null or x."name" ilike v_search)
        and (v_after is null or (
          x."created_at" <= (v_after ->> 0)::timestamptz
          and (
            (x."created_at" < (v_after ->> 0)::timestamptz)
            or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'lastRunAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."org_id", 'name', x."name", 'description', x."description", 'created_at', x."created_at") || jsonb_build_object(
      'item_count', (select count(*) from "better_supabase"."eval_items" i where i."dataset_id" = x."id"),
      'run_count', (select count(*) from "better_supabase"."eval_runs" y where y."dataset_id" = x."id"),
      'last_run_at', (select max(y."created_at") from "better_supabase"."eval_runs" y where y."dataset_id" = x."id")
    ) as j, jsonb_build_array((coalesce((select max(y."created_at") from "better_supabase"."eval_runs" y where y."dataset_id" = x."id"), 'epoch'::timestamptz))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."eval_datasets" x
      where coalesce(x."org_id"::text, '') = coalesce(page_eval_datasets.tenant::text, '')
        and (
      not (
        v_filters -> 'id' is not null
        and jsonb_typeof(v_filters -> 'id') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'id') = 'array'
          and jsonb_array_length(v_filters -> 'id') = 0
        )
      )
      or x."id" = any((case
        when jsonb_typeof(v_filters -> 'id') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'id'))
        else array[v_filters ->> 'id']
      end)::uuid[])
    )
        and (v_search is null or x."name" ilike v_search)
        and (v_after is null or (coalesce((select max(y."created_at") from "better_supabase"."eval_runs" y where y."dataset_id" = x."id"), 'epoch'::timestamptz), x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by coalesce((select max(y."created_at") from "better_supabase"."eval_runs" y where y."dataset_id" = x."id"), 'epoch'::timestamptz) asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'lastRunAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."org_id", 'name', x."name", 'description', x."description", 'created_at', x."created_at") || jsonb_build_object(
      'item_count', (select count(*) from "better_supabase"."eval_items" i where i."dataset_id" = x."id"),
      'run_count', (select count(*) from "better_supabase"."eval_runs" y where y."dataset_id" = x."id"),
      'last_run_at', (select max(y."created_at") from "better_supabase"."eval_runs" y where y."dataset_id" = x."id")
    ) as j, jsonb_build_array((coalesce((select max(y."created_at") from "better_supabase"."eval_runs" y where y."dataset_id" = x."id"), 'epoch'::timestamptz))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."eval_datasets" x
      where coalesce(x."org_id"::text, '') = coalesce(page_eval_datasets.tenant::text, '')
        and (
      not (
        v_filters -> 'id' is not null
        and jsonb_typeof(v_filters -> 'id') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'id') = 'array'
          and jsonb_array_length(v_filters -> 'id') = 0
        )
      )
      or x."id" = any((case
        when jsonb_typeof(v_filters -> 'id') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'id'))
        else array[v_filters ->> 'id']
      end)::uuid[])
    )
        and (v_search is null or x."name" ilike v_search)
        and (v_after is null or (
          coalesce((select max(y."created_at") from "better_supabase"."eval_runs" y where y."dataset_id" = x."id"), 'epoch'::timestamptz) <= (v_after ->> 0)::timestamptz
          and (
            (coalesce((select max(y."created_at") from "better_supabase"."eval_runs" y where y."dataset_id" = x."id"), 'epoch'::timestamptz) < (v_after ->> 0)::timestamptz)
            or (coalesce((select max(y."created_at") from "better_supabase"."eval_runs" y where y."dataset_id" = x."id"), 'epoch'::timestamptz) = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by coalesce((select max(y."created_at") from "better_supabase"."eval_runs" y where y."dataset_id" = x."id"), 'epoch'::timestamptz) desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."eval_datasets" x
      where coalesce(x."org_id"::text, '') = coalesce(page_eval_datasets.tenant::text, '')
        and (
      not (
        v_filters -> 'id' is not null
        and jsonb_typeof(v_filters -> 'id') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'id') = 'array'
          and jsonb_array_length(v_filters -> 'id') = 0
        )
      )
      or x."id" = any((case
        when jsonb_typeof(v_filters -> 'id') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'id'))
        else array[v_filters ->> 'id']
      end)::uuid[])
    )
        and (v_search is null or x."name" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."page_eval_datasets"(uuid, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."page_eval_datasets"(uuid, jsonb) to service_role;

-- A tenant's runs (the system's when tenant is null) as a keyset page (ADR
-- 1077), newest first. filters is { datasetId (a uuid or a list), status,
-- model, promptName (a value or a list), search (prompt name, model), sort
-- (createdAt, finishedAt), direction, facet, count, limit, after,
-- paged, total, totalCap }.
create or replace function "better_supabase"."page_eval_runs"(tenant uuid default null, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_eval_runs.filters, '{}'::jsonb);
  v_search text := case when nullif(trim(v_filters ->> 'search'), '') is null then null
    else '%' || replace(replace(replace(trim(v_filters ->> 'search'), '\', '\\'), '%', '\%'), '_', '\_') || '%' end;
  v_limit integer := least(greatest(coalesce((v_filters ->> 'limit')::integer, 50), 1), 200);
  v_after jsonb := v_filters -> 'after';
  v_paged boolean := coalesce((v_filters ->> 'paged')::boolean, false);
  v_total_cap integer := least(greatest(coalesce((v_filters ->> 'totalCap')::integer, 10000), 1), 100000);
  v_items jsonb;
  v_more boolean;
  v_next jsonb;
  v_total integer;
  v_sort text := nullif(v_filters ->> 'sort', '');
  v_dir text := nullif(v_filters ->> 'direction', '');
  v_facet text := nullif(v_filters ->> 'facet', '');
  v_count boolean := coalesce((v_filters ->> 'count')::boolean, false);
  v_result jsonb;
begin
  if exists (
      select 1
      from jsonb_array_elements_text(
        case
          when jsonb_typeof(v_filters -> 'datasetId') = 'array' then v_filters -> 'datasetId'
          when jsonb_typeof(v_filters -> 'datasetId') in ('string', 'number') then jsonb_build_array(v_filters -> 'datasetId')
          else '[]'::jsonb
        end
      ) s
      where s !~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$'
    ) then
    raise exception 'datasetId is a uuid' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('status', 'model', 'promptName') then
      raise exception 'facet is one of status, model, promptName' using errcode = '22023', hint = 'AI_EVAL_INVALID';
    end if;
    with s as (
      select (case v_facet when 'status' then (x."status")::text when 'model' then (x."model")::text when 'promptName' then (x."prompt_name")::text end) as v
      from "better_supabase"."eval_runs" x
      where coalesce(x."org_id"::text, '') = coalesce(page_eval_runs.tenant::text, '')
        and (
      not (
        v_filters -> 'datasetId' is not null
        and jsonb_typeof(v_filters -> 'datasetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'datasetId') = 'array'
          and jsonb_array_length(v_filters -> 'datasetId') = 0
        )
      )
      or x."dataset_id" = any((case
        when jsonb_typeof(v_filters -> 'datasetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'datasetId'))
        else array[v_filters ->> 'datasetId']
      end)::uuid[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'model' is not null
        and jsonb_typeof(v_filters -> 'model') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'model') = 'array'
          and jsonb_array_length(v_filters -> 'model') = 0
        )
      )
      or (x."model")::text = any((case
        when jsonb_typeof(v_filters -> 'model') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'model'))
        else array[v_filters ->> 'model']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'promptName' is not null
        and jsonb_typeof(v_filters -> 'promptName') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'promptName') = 'array'
          and jsonb_array_length(v_filters -> 'promptName') = 0
        )
      )
      or (x."prompt_name")::text = any((case
        when jsonb_typeof(v_filters -> 'promptName') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'promptName'))
        else array[v_filters ->> 'promptName']
      end)::text[])
    )
        and (v_search is null or x."prompt_name" ilike v_search or x."model" ilike v_search)
      limit v_total_cap + 1
    )
    select jsonb_build_object('facet', v_facet, 'values', coalesce(jsonb_agg(jsonb_build_object('value', g.v, 'count', jsonb_build_object('value', g.n, 'exact', g.exact)) order by g.n desc, g.v), '[]'::jsonb))
    into v_result
    from (
      select s.v, count(*) as n, (select count(*) from s) <= v_total_cap as exact
      from s where s.v is not null group by s.v order by n desc, s.v limit 100
    ) g;
    return v_result;
  end if;
  if v_count then
    select count(*) into v_total from (
      select 1 from "better_supabase"."eval_runs" x
      where coalesce(x."org_id"::text, '') = coalesce(page_eval_runs.tenant::text, '')
        and (
      not (
        v_filters -> 'datasetId' is not null
        and jsonb_typeof(v_filters -> 'datasetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'datasetId') = 'array'
          and jsonb_array_length(v_filters -> 'datasetId') = 0
        )
      )
      or x."dataset_id" = any((case
        when jsonb_typeof(v_filters -> 'datasetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'datasetId'))
        else array[v_filters ->> 'datasetId']
      end)::uuid[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'model' is not null
        and jsonb_typeof(v_filters -> 'model') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'model') = 'array'
          and jsonb_array_length(v_filters -> 'model') = 0
        )
      )
      or (x."model")::text = any((case
        when jsonb_typeof(v_filters -> 'model') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'model'))
        else array[v_filters ->> 'model']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'promptName' is not null
        and jsonb_typeof(v_filters -> 'promptName') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'promptName') = 'array'
          and jsonb_array_length(v_filters -> 'promptName') = 0
        )
      )
      or (x."prompt_name")::text = any((case
        when jsonb_typeof(v_filters -> 'promptName') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'promptName'))
        else array[v_filters ->> 'promptName']
      end)::text[])
    )
        and (v_search is null or x."prompt_name" ilike v_search or x."model" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('createdAt', 'finishedAt') then
    raise exception 'sort is one of createdAt, finishedAt' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'dataset_id', x."dataset_id", 'tenant_id', x."org_id", 'prompt_name', x."prompt_name", 'prompt_version', x."prompt_version", 'model', x."model", 'config', x."config", 'scorers', x."scorers", 'scorer_hash', x."scorer_hash", 'split', x."split", 'status', x."status", 'summary', x."summary", 'created_at', x."created_at", 'finished_at', x."finished_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."eval_runs" x
      where coalesce(x."org_id"::text, '') = coalesce(page_eval_runs.tenant::text, '')
        and (
      not (
        v_filters -> 'datasetId' is not null
        and jsonb_typeof(v_filters -> 'datasetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'datasetId') = 'array'
          and jsonb_array_length(v_filters -> 'datasetId') = 0
        )
      )
      or x."dataset_id" = any((case
        when jsonb_typeof(v_filters -> 'datasetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'datasetId'))
        else array[v_filters ->> 'datasetId']
      end)::uuid[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'model' is not null
        and jsonb_typeof(v_filters -> 'model') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'model') = 'array'
          and jsonb_array_length(v_filters -> 'model') = 0
        )
      )
      or (x."model")::text = any((case
        when jsonb_typeof(v_filters -> 'model') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'model'))
        else array[v_filters ->> 'model']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'promptName' is not null
        and jsonb_typeof(v_filters -> 'promptName') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'promptName') = 'array'
          and jsonb_array_length(v_filters -> 'promptName') = 0
        )
      )
      or (x."prompt_name")::text = any((case
        when jsonb_typeof(v_filters -> 'promptName') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'promptName'))
        else array[v_filters ->> 'promptName']
      end)::text[])
    )
        and (v_search is null or x."prompt_name" ilike v_search or x."model" ilike v_search)
        and (v_after is null or (
          x."created_at" >= (v_after ->> 0)::timestamptz
          and (
            (x."created_at" > (v_after ->> 0)::timestamptz)
            or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by x."created_at" asc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'dataset_id', x."dataset_id", 'tenant_id', x."org_id", 'prompt_name', x."prompt_name", 'prompt_version', x."prompt_version", 'model', x."model", 'config', x."config", 'scorers', x."scorers", 'scorer_hash', x."scorer_hash", 'split', x."split", 'status', x."status", 'summary', x."summary", 'created_at', x."created_at", 'finished_at', x."finished_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."eval_runs" x
      where coalesce(x."org_id"::text, '') = coalesce(page_eval_runs.tenant::text, '')
        and (
      not (
        v_filters -> 'datasetId' is not null
        and jsonb_typeof(v_filters -> 'datasetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'datasetId') = 'array'
          and jsonb_array_length(v_filters -> 'datasetId') = 0
        )
      )
      or x."dataset_id" = any((case
        when jsonb_typeof(v_filters -> 'datasetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'datasetId'))
        else array[v_filters ->> 'datasetId']
      end)::uuid[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'model' is not null
        and jsonb_typeof(v_filters -> 'model') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'model') = 'array'
          and jsonb_array_length(v_filters -> 'model') = 0
        )
      )
      or (x."model")::text = any((case
        when jsonb_typeof(v_filters -> 'model') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'model'))
        else array[v_filters ->> 'model']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'promptName' is not null
        and jsonb_typeof(v_filters -> 'promptName') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'promptName') = 'array'
          and jsonb_array_length(v_filters -> 'promptName') = 0
        )
      )
      or (x."prompt_name")::text = any((case
        when jsonb_typeof(v_filters -> 'promptName') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'promptName'))
        else array[v_filters ->> 'promptName']
      end)::text[])
    )
        and (v_search is null or x."prompt_name" ilike v_search or x."model" ilike v_search)
        and (v_after is null or (x."created_at", x."id") < ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" desc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'dataset_id', x."dataset_id", 'tenant_id', x."org_id", 'prompt_name', x."prompt_name", 'prompt_version', x."prompt_version", 'model', x."model", 'config', x."config", 'scorers', x."scorers", 'scorer_hash', x."scorer_hash", 'split', x."split", 'status', x."status", 'summary', x."summary", 'created_at', x."created_at", 'finished_at', x."finished_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."eval_runs" x
      where coalesce(x."org_id"::text, '') = coalesce(page_eval_runs.tenant::text, '')
        and (
      not (
        v_filters -> 'datasetId' is not null
        and jsonb_typeof(v_filters -> 'datasetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'datasetId') = 'array'
          and jsonb_array_length(v_filters -> 'datasetId') = 0
        )
      )
      or x."dataset_id" = any((case
        when jsonb_typeof(v_filters -> 'datasetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'datasetId'))
        else array[v_filters ->> 'datasetId']
      end)::uuid[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'model' is not null
        and jsonb_typeof(v_filters -> 'model') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'model') = 'array'
          and jsonb_array_length(v_filters -> 'model') = 0
        )
      )
      or (x."model")::text = any((case
        when jsonb_typeof(v_filters -> 'model') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'model'))
        else array[v_filters ->> 'model']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'promptName' is not null
        and jsonb_typeof(v_filters -> 'promptName') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'promptName') = 'array'
          and jsonb_array_length(v_filters -> 'promptName') = 0
        )
      )
      or (x."prompt_name")::text = any((case
        when jsonb_typeof(v_filters -> 'promptName') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'promptName'))
        else array[v_filters ->> 'promptName']
      end)::text[])
    )
        and (v_search is null or x."prompt_name" ilike v_search or x."model" ilike v_search)
        and (v_after is null or (
          x."created_at" >= (v_after ->> 0)::timestamptz
          and (
            (x."created_at" > (v_after ->> 0)::timestamptz)
            or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by x."created_at" asc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'dataset_id', x."dataset_id", 'tenant_id', x."org_id", 'prompt_name', x."prompt_name", 'prompt_version', x."prompt_version", 'model', x."model", 'config', x."config", 'scorers', x."scorers", 'scorer_hash', x."scorer_hash", 'split', x."split", 'status', x."status", 'summary', x."summary", 'created_at', x."created_at", 'finished_at', x."finished_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."eval_runs" x
      where coalesce(x."org_id"::text, '') = coalesce(page_eval_runs.tenant::text, '')
        and (
      not (
        v_filters -> 'datasetId' is not null
        and jsonb_typeof(v_filters -> 'datasetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'datasetId') = 'array'
          and jsonb_array_length(v_filters -> 'datasetId') = 0
        )
      )
      or x."dataset_id" = any((case
        when jsonb_typeof(v_filters -> 'datasetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'datasetId'))
        else array[v_filters ->> 'datasetId']
      end)::uuid[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'model' is not null
        and jsonb_typeof(v_filters -> 'model') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'model') = 'array'
          and jsonb_array_length(v_filters -> 'model') = 0
        )
      )
      or (x."model")::text = any((case
        when jsonb_typeof(v_filters -> 'model') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'model'))
        else array[v_filters ->> 'model']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'promptName' is not null
        and jsonb_typeof(v_filters -> 'promptName') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'promptName') = 'array'
          and jsonb_array_length(v_filters -> 'promptName') = 0
        )
      )
      or (x."prompt_name")::text = any((case
        when jsonb_typeof(v_filters -> 'promptName') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'promptName'))
        else array[v_filters ->> 'promptName']
      end)::text[])
    )
        and (v_search is null or x."prompt_name" ilike v_search or x."model" ilike v_search)
        and (v_after is null or (x."created_at", x."id") < ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" desc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'finishedAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'dataset_id', x."dataset_id", 'tenant_id', x."org_id", 'prompt_name', x."prompt_name", 'prompt_version', x."prompt_version", 'model', x."model", 'config', x."config", 'scorers', x."scorers", 'scorer_hash', x."scorer_hash", 'split', x."split", 'status', x."status", 'summary', x."summary", 'created_at', x."created_at", 'finished_at', x."finished_at") as j, jsonb_build_array((coalesce(x."finished_at", 'epoch'::timestamptz))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."eval_runs" x
      where coalesce(x."org_id"::text, '') = coalesce(page_eval_runs.tenant::text, '')
        and (
      not (
        v_filters -> 'datasetId' is not null
        and jsonb_typeof(v_filters -> 'datasetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'datasetId') = 'array'
          and jsonb_array_length(v_filters -> 'datasetId') = 0
        )
      )
      or x."dataset_id" = any((case
        when jsonb_typeof(v_filters -> 'datasetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'datasetId'))
        else array[v_filters ->> 'datasetId']
      end)::uuid[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'model' is not null
        and jsonb_typeof(v_filters -> 'model') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'model') = 'array'
          and jsonb_array_length(v_filters -> 'model') = 0
        )
      )
      or (x."model")::text = any((case
        when jsonb_typeof(v_filters -> 'model') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'model'))
        else array[v_filters ->> 'model']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'promptName' is not null
        and jsonb_typeof(v_filters -> 'promptName') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'promptName') = 'array'
          and jsonb_array_length(v_filters -> 'promptName') = 0
        )
      )
      or (x."prompt_name")::text = any((case
        when jsonb_typeof(v_filters -> 'promptName') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'promptName'))
        else array[v_filters ->> 'promptName']
      end)::text[])
    )
        and (v_search is null or x."prompt_name" ilike v_search or x."model" ilike v_search)
        and (v_after is null or (
          coalesce(x."finished_at", 'epoch'::timestamptz) >= (v_after ->> 0)::timestamptz
          and (
            (coalesce(x."finished_at", 'epoch'::timestamptz) > (v_after ->> 0)::timestamptz)
            or (coalesce(x."finished_at", 'epoch'::timestamptz) = (v_after ->> 0)::timestamptz and x."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by coalesce(x."finished_at", 'epoch'::timestamptz) asc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'finishedAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'dataset_id', x."dataset_id", 'tenant_id', x."org_id", 'prompt_name', x."prompt_name", 'prompt_version', x."prompt_version", 'model', x."model", 'config', x."config", 'scorers', x."scorers", 'scorer_hash', x."scorer_hash", 'split', x."split", 'status', x."status", 'summary', x."summary", 'created_at', x."created_at", 'finished_at', x."finished_at") as j, jsonb_build_array((coalesce(x."finished_at", 'epoch'::timestamptz))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."eval_runs" x
      where coalesce(x."org_id"::text, '') = coalesce(page_eval_runs.tenant::text, '')
        and (
      not (
        v_filters -> 'datasetId' is not null
        and jsonb_typeof(v_filters -> 'datasetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'datasetId') = 'array'
          and jsonb_array_length(v_filters -> 'datasetId') = 0
        )
      )
      or x."dataset_id" = any((case
        when jsonb_typeof(v_filters -> 'datasetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'datasetId'))
        else array[v_filters ->> 'datasetId']
      end)::uuid[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'model' is not null
        and jsonb_typeof(v_filters -> 'model') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'model') = 'array'
          and jsonb_array_length(v_filters -> 'model') = 0
        )
      )
      or (x."model")::text = any((case
        when jsonb_typeof(v_filters -> 'model') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'model'))
        else array[v_filters ->> 'model']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'promptName' is not null
        and jsonb_typeof(v_filters -> 'promptName') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'promptName') = 'array'
          and jsonb_array_length(v_filters -> 'promptName') = 0
        )
      )
      or (x."prompt_name")::text = any((case
        when jsonb_typeof(v_filters -> 'promptName') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'promptName'))
        else array[v_filters ->> 'promptName']
      end)::text[])
    )
        and (v_search is null or x."prompt_name" ilike v_search or x."model" ilike v_search)
        and (v_after is null or (coalesce(x."finished_at", 'epoch'::timestamptz), x."id") < ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by coalesce(x."finished_at", 'epoch'::timestamptz) desc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."eval_runs" x
      where coalesce(x."org_id"::text, '') = coalesce(page_eval_runs.tenant::text, '')
        and (
      not (
        v_filters -> 'datasetId' is not null
        and jsonb_typeof(v_filters -> 'datasetId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'datasetId') = 'array'
          and jsonb_array_length(v_filters -> 'datasetId') = 0
        )
      )
      or x."dataset_id" = any((case
        when jsonb_typeof(v_filters -> 'datasetId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'datasetId'))
        else array[v_filters ->> 'datasetId']
      end)::uuid[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'model' is not null
        and jsonb_typeof(v_filters -> 'model') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'model') = 'array'
          and jsonb_array_length(v_filters -> 'model') = 0
        )
      )
      or (x."model")::text = any((case
        when jsonb_typeof(v_filters -> 'model') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'model'))
        else array[v_filters ->> 'model']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'promptName' is not null
        and jsonb_typeof(v_filters -> 'promptName') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'promptName') = 'array'
          and jsonb_array_length(v_filters -> 'promptName') = 0
        )
      )
      or (x."prompt_name")::text = any((case
        when jsonb_typeof(v_filters -> 'promptName') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'promptName'))
        else array[v_filters ->> 'promptName']
      end)::text[])
    )
        and (v_search is null or x."prompt_name" ilike v_search or x."model" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."page_eval_runs"(uuid, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."page_eval_runs"(uuid, jsonb) to service_role;

-- Adds items, each an object with input and optionally expected, metadata and
-- split (main or holdout). Returns the number added; a dataset holds at most 5000.
create or replace function "better_supabase"."create_eval_items"(dataset uuid, items jsonb)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_count integer;
begin
  if not exists (select 1 from "better_supabase"."eval_datasets" x where x."id" = create_eval_items.dataset) then
    raise exception 'No eval dataset %', create_eval_items.dataset using errcode = 'P0002', hint = 'AI_EVAL_DATASET_NOT_FOUND';
  end if;
  if jsonb_typeof(create_eval_items.items) is distinct from 'array' then
    raise exception 'items must be a JSON array' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  if exists (select 1 from jsonb_array_elements(create_eval_items.items) e where jsonb_typeof(e.value) <> 'object' or not (e.value ? 'input')) then
    raise exception 'every item needs an input' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  if exists (select 1 from jsonb_array_elements(create_eval_items.items) e where coalesce(e.value ->> 'split', 'main') not in ('main', 'holdout')) then
    raise exception 'split must be main or holdout' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  if (select count(*) from "better_supabase"."eval_items" x where x."dataset_id" = create_eval_items.dataset) + jsonb_array_length(create_eval_items.items) > 5000 then
    raise exception 'A dataset holds at most 5000 items' using errcode = '54000', hint = 'AI_EVAL_DATASET_FULL';
  end if;
  insert into "better_supabase"."eval_items" ("dataset_id", "input", "expected", "metadata", "split")
  select create_eval_items.dataset, e.value -> 'input', e.value -> 'expected', coalesce(e.value -> 'metadata', '{}'::jsonb), coalesce(e.value ->> 'split', 'main')
  from jsonb_array_elements(create_eval_items.items) e;
  get diagnostics v_count = row_count;
  return v_count;
end;
$$;
revoke execute on function "better_supabase"."create_eval_items"(uuid, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."create_eval_items"(uuid, jsonb) to service_role;

-- Needs the ai-chat block, which is not installed here.
create or replace function "better_supabase"."create_eval_items_from_feedback"(dataset uuid, rating integer default -1, since timestamptz default null, max_rows integer default 100)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
begin
  raise exception 'create_eval_items_from_feedback needs the ai-chat block' using errcode = '55000', hint = 'AI_EVAL_FEEDBACK_UNAVAILABLE';
end;
$$;
revoke execute on function "better_supabase"."create_eval_items_from_feedback"(uuid, integer, timestamptz, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."create_eval_items_from_feedback"(uuid, integer, timestamptz, integer) to service_role;

-- The items of a dataset in id order after the given id. With pending_run,
-- only the items of that run's split that it has no result for yet, so a job
-- can resume.
create or replace function "better_supabase"."list_eval_items"(dataset uuid, pending_run uuid default null, after uuid default null, max_rows integer default 100)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', p."id", 'dataset_id', p."dataset_id", 'input', p."input", 'expected', p."expected", 'metadata', p."metadata", 'source_chat_id', p."source_chat_id", 'source_message_id', p."source_message_id", 'split', p."split", 'created_at', p."created_at") order by p."id"), '[]'::jsonb)
    from (
      select x.* from "better_supabase"."eval_items" x
      where x."dataset_id" = list_eval_items.dataset
        and (list_eval_items.after is null or x."id" > list_eval_items.after)
        and (list_eval_items.pending_run is null or (
          x."split" = (select y."split" from "better_supabase"."eval_runs" y where y."id" = list_eval_items.pending_run)
          and not exists (
            select 1 from "better_supabase"."eval_results" y where y."run_id" = list_eval_items.pending_run and y."item_id" = x."id"
          )
        ))
      order by x."id"
      limit least(greatest(coalesce(list_eval_items.max_rows, 100), 1), 1000)
    ) p
  );
end;
$$;
revoke execute on function "better_supabase"."list_eval_items"(uuid, uuid, uuid, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."list_eval_items"(uuid, uuid, uuid, integer) to service_role;

-- Starts a run of a dataset against one prompt version and model. config
-- holds what else decides the output (provider, temperature, topP,
-- maxOutputTokens, seed), so a compare can tell runs apart. scorers describes
-- the scorers the run uses and is kept with it, with a hash compare checks. An
-- llm_judge scorer needs a judgeModel other than the model under test, since a
-- model never grades itself. split is the part of the dataset the run covers.
-- calibration refuses an llm_judge scorer whose latest calibration is below its
-- minAgreementBps or has fewer labels than its minItems (20 without one).

create or replace function "better_supabase"."create_eval_run"(dataset uuid, prompt_name text, prompt_version integer, model text, scorers jsonb default '[]'::jsonb, config jsonb default '{}'::jsonb, split text default 'main', calibration jsonb default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_dataset "better_supabase"."eval_datasets"%rowtype;
  v_row "better_supabase"."eval_runs"%rowtype;
  v_scorers jsonb := coalesce(create_eval_run.scorers, '[]'::jsonb);
  v_config jsonb := coalesce(create_eval_run.config, '{}'::jsonb);
begin
  select x.* into v_dataset from "better_supabase"."eval_datasets" x where x."id" = create_eval_run.dataset;
  if not found then
    raise exception 'No eval dataset %', create_eval_run.dataset using errcode = 'P0002', hint = 'AI_EVAL_DATASET_NOT_FOUND';
  end if;
  if jsonb_typeof(v_scorers) <> 'array' or jsonb_typeof(v_config) <> 'object' then
    raise exception 'scorers must be a JSON array and config a JSON object' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  if exists (
    select 1 from jsonb_array_elements(v_scorers) e
    where e.value ->> 'kind' = 'llm_judge' and coalesce(e.value ->> 'judgeModel', '') = ''
  ) then
    raise exception 'An llm_judge scorer needs a judgeModel' using errcode = '22023', hint = 'AI_EVAL_JUDGE_INVALID';
  end if;
  if exists (
    select 1 from jsonb_array_elements(v_scorers) e
    where e.value ->> 'kind' = 'llm_judge' and e.value ->> 'judgeModel' = create_eval_run.model
  ) then
    raise exception 'The judge model % is the model under test', create_eval_run.model using errcode = '22023', hint = 'AI_EVAL_JUDGE_INVALID';
  end if;
  if coalesce(create_eval_run.split, 'main') not in ('main', 'holdout') then
    raise exception 'split must be main or holdout' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  if create_eval_run.calibration is not null then
    if jsonb_typeof(create_eval_run.calibration) <> 'object' or jsonb_typeof(create_eval_run.calibration -> 'minAgreementBps') is distinct from 'number' then
      raise exception 'calibration needs a minAgreementBps' using errcode = '22023', hint = 'AI_EVAL_INVALID';
    end if;
    if exists (
      select 1 from jsonb_array_elements(v_scorers) e
      where e.value ->> 'kind' = 'llm_judge' and not exists (
        select 1 from (
          select k."agreement_bps" as agreement, k."items" as labelled
          from "better_supabase"."eval_calibrations" k
          where k."scorer_hash" = encode(extensions.digest(e.value::text, 'sha256'), 'hex')
            and (k."org_id" is null or k."org_id" = v_dataset."org_id")
          order by k."created_at" desc limit 1
        ) latest
        where latest.agreement >= (create_eval_run.calibration ->> 'minAgreementBps')::numeric
          and latest.labelled >= coalesce((create_eval_run.calibration ->> 'minItems')::numeric, 20)
      )
    ) then
      raise exception 'An llm_judge scorer has no calibration that meets the requirement' using errcode = '22023', hint = 'AI_EVAL_JUDGE_UNCALIBRATED';
    end if;
  end if;
  insert into "better_supabase"."eval_runs" ("dataset_id", "org_id", "prompt_name", "prompt_version", "model", "config", "scorers", "scorer_hash", "split")
  values (create_eval_run.dataset, v_dataset."org_id", create_eval_run.prompt_name, create_eval_run.prompt_version, create_eval_run.model, v_config, v_scorers, encode(extensions.digest(v_scorers::text, 'sha256'), 'hex'), coalesce(create_eval_run.split, 'main'))
  returning * into v_row;
  return jsonb_build_object('id', v_row."id", 'dataset_id', v_row."dataset_id", 'tenant_id', v_row."org_id", 'prompt_name', v_row."prompt_name", 'prompt_version', v_row."prompt_version", 'model', v_row."model", 'config', v_row."config", 'scorers', v_row."scorers", 'scorer_hash', v_row."scorer_hash", 'split', v_row."split", 'status', v_row."status", 'summary', v_row."summary", 'created_at', v_row."created_at", 'finished_at', v_row."finished_at");
end;
$$;
revoke execute on function "better_supabase"."create_eval_run"(uuid, text, integer, text, jsonb, jsonb, text, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."create_eval_run"(uuid, text, integer, text, jsonb, jsonb, text, jsonb) to service_role;

-- Stores the output and scores of one item in a running run, replacing an
-- earlier result so a retried job is safe. scores maps a scorer name to
-- { score, passed, reason }; the result passes when there is no error and
-- every scorer passed.
create or replace function "better_supabase"."record_eval_result"(run uuid, item uuid, output text default null, scores jsonb default '{}'::jsonb, error text default null, latency_ms integer default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_run "better_supabase"."eval_runs"%rowtype;
  v_row "better_supabase"."eval_results"%rowtype;
  v_scores jsonb := coalesce(record_eval_result.scores, '{}'::jsonb);
begin
  select x.* into v_run from "better_supabase"."eval_runs" x where x."id" = record_eval_result.run;
  if not found then
    raise exception 'No eval run %', record_eval_result.run using errcode = 'P0002', hint = 'AI_EVAL_RUN_NOT_FOUND';
  end if;
  if v_run."status" <> 'running' then
    raise exception 'Eval run % is closed', record_eval_result.run using errcode = '55000', hint = 'AI_EVAL_RUN_CLOSED';
  end if;
  if not exists (select 1 from "better_supabase"."eval_items" x where x."id" = record_eval_result.item and x."dataset_id" = v_run."dataset_id") then
    raise exception 'No eval item %', record_eval_result.item using errcode = 'P0002', hint = 'AI_EVAL_ITEM_NOT_FOUND';
  end if;
  if jsonb_typeof(v_scores) <> 'object' then
    raise exception 'scores must be a JSON object' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  insert into "better_supabase"."eval_results" ("run_id", "item_id", "output", "scores", "passed", "error", "latency_ms")
  values (record_eval_result.run, record_eval_result.item, record_eval_result.output, v_scores,
    record_eval_result.error is null and not exists (select 1 from jsonb_each(v_scores) e where (e.value ->> 'passed') is distinct from 'true'),
    record_eval_result.error, record_eval_result.latency_ms)
  on conflict ("run_id", "item_id") do update set
    "output" = excluded."output", "scores" = excluded."scores", "passed" = excluded."passed",
    "error" = excluded."error", "latency_ms" = excluded."latency_ms", "created_at" = now()
  returning * into v_row;
  return jsonb_build_object('run_id', v_row."run_id", 'item_id', v_row."item_id", 'output', v_row."output", 'scores', v_row."scores", 'passed', v_row."passed", 'error', v_row."error", 'latency_ms', v_row."latency_ms", 'created_at', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."record_eval_result"(uuid, uuid, text, jsonb, text, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."record_eval_result"(uuid, uuid, text, jsonb, text, integer) to service_role;

-- The totals of a run: results, passed, failed, errored, the pass rate and the
-- average score and pass rate per scorer.
create or replace function "better_supabase"."eval_run_summary"(run uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'total', count(*),
    'passed', count(*) filter (where x."passed"),
    'failed', count(*) filter (where not x."passed" and x."error" is null),
    'errored', count(*) filter (where x."error" is not null),
    'passRate', coalesce(round(avg(case when x."passed" then 1 else 0 end), 4), 0),
    'scorers', coalesce((
      select jsonb_object_agg(t.name, jsonb_build_object('avg', t.mean, 'passRate', t.rate))
      from (
        select e.key as name, round(avg((e.value ->> 'score')::numeric), 4) as mean,
          round(avg(case when (e.value ->> 'passed') = 'true' then 1 else 0 end), 4) as rate
        from "better_supabase"."eval_results" y, jsonb_each(y."scores") e
        where y."run_id" = eval_run_summary.run
        group by e.key
      ) t
    ), '{}'::jsonb)
  )
  from "better_supabase"."eval_results" x where x."run_id" = eval_run_summary.run;
$$;
revoke execute on function "better_supabase"."eval_run_summary"(uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."eval_run_summary"(uuid) to service_role;

-- Closes a running run (completed, failed or cancelled) and stores its summary.
create or replace function "better_supabase"."finish_eval_run"(run uuid, status text default 'completed')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."eval_runs"%rowtype;
begin
  if finish_eval_run.status not in ('completed', 'failed', 'cancelled') then
    raise exception 'status must be completed, failed or cancelled' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  update "better_supabase"."eval_runs" x set "status" = finish_eval_run.status, "summary" = "better_supabase"."eval_run_summary"(finish_eval_run.run), "finished_at" = now()
  where x."id" = finish_eval_run.run and x."status" = 'running'
  returning * into v_row;
  if not found then
    select x.* into v_row from "better_supabase"."eval_runs" x where x."id" = finish_eval_run.run;
    if not found then
      raise exception 'No eval run %', finish_eval_run.run using errcode = 'P0002', hint = 'AI_EVAL_RUN_NOT_FOUND';
    end if;
  end if;
  return jsonb_build_object('id', v_row."id", 'dataset_id', v_row."dataset_id", 'tenant_id', v_row."org_id", 'prompt_name', v_row."prompt_name", 'prompt_version', v_row."prompt_version", 'model', v_row."model", 'config', v_row."config", 'scorers', v_row."scorers", 'scorer_hash', v_row."scorer_hash", 'split', v_row."split", 'status', v_row."status", 'summary', v_row."summary", 'created_at', v_row."created_at", 'finished_at', v_row."finished_at");
end;
$$;
revoke execute on function "better_supabase"."finish_eval_run"(uuid, text) from public, anon, authenticated;
grant execute on function "better_supabase"."finish_eval_run"(uuid, text) to service_role;

create or replace function "better_supabase"."get_eval_run"(run uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."eval_runs"%rowtype;
begin
  select x.* into v_row from "better_supabase"."eval_runs" x where x."id" = get_eval_run.run;
  if not found then
    return null;
  end if;
  return jsonb_build_object('id', v_row."id", 'dataset_id', v_row."dataset_id", 'tenant_id', v_row."org_id", 'prompt_name', v_row."prompt_name", 'prompt_version', v_row."prompt_version", 'model', v_row."model", 'config', v_row."config", 'scorers', v_row."scorers", 'scorer_hash', v_row."scorer_hash", 'split', v_row."split", 'status', v_row."status", 'summary', v_row."summary", 'created_at', v_row."created_at", 'finished_at', v_row."finished_at");
end;
$$;
revoke execute on function "better_supabase"."get_eval_run"(uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."get_eval_run"(uuid) to service_role;

-- The runs of a dataset, newest first.
create or replace function "better_supabase"."list_eval_runs"(dataset uuid, max_rows integer default 50)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', p."id", 'dataset_id', p."dataset_id", 'tenant_id', p."org_id", 'prompt_name', p."prompt_name", 'prompt_version', p."prompt_version", 'model', p."model", 'config', p."config", 'scorers', p."scorers", 'scorer_hash', p."scorer_hash", 'split', p."split", 'status', p."status", 'summary', p."summary", 'created_at', p."created_at", 'finished_at', p."finished_at") order by p."created_at" desc), '[]'::jsonb)
    from (
      select x.* from "better_supabase"."eval_runs" x where x."dataset_id" = list_eval_runs.dataset
      order by x."created_at" desc limit least(greatest(coalesce(list_eval_runs.max_rows, 100), 1), 1000)
    ) p
  );
end;
$$;
revoke execute on function "better_supabase"."list_eval_runs"(uuid, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."list_eval_runs"(uuid, integer) to service_role;

-- The results of a run in item order after the given item, optionally only
-- the ones that did not pass.
create or replace function "better_supabase"."list_eval_results"(run uuid, only_failed boolean default false, after uuid default null, max_rows integer default 100)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  return (
    select coalesce(jsonb_agg(jsonb_build_object('run_id', p."run_id", 'item_id', p."item_id", 'output', p."output", 'scores', p."scores", 'passed', p."passed", 'error', p."error", 'latency_ms', p."latency_ms", 'created_at', p."created_at") order by p."item_id"), '[]'::jsonb)
    from (
      select x.* from "better_supabase"."eval_results" x
      where x."run_id" = list_eval_results.run
        and (not coalesce(list_eval_results.only_failed, false) or not x."passed")
        and (list_eval_results.after is null or x."item_id" > list_eval_results.after)
      order by x."item_id" limit least(greatest(coalesce(list_eval_results.max_rows, 100), 1), 1000)
    ) p
  );
end;
$$;
revoke execute on function "better_supabase"."list_eval_results"(uuid, boolean, uuid, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."list_eval_results"(uuid, boolean, uuid, integer) to service_role;

-- Compares two runs of the same dataset. An item regressed when the base run
-- passed it and the candidate did not, or, with score_drop, when its average
-- score fell by more than that. It improved on the reverse. Items only one run
-- has a result for count as missing. Runs compare only under the same sampling
-- (temperature, topP, maxOutputTokens, seed), split and scorers: a
-- difference is refused unless allow_mismatch is true, and mismatches names
-- each one either way. The model and provider may differ, since that is what
-- a compare usually tests.

create or replace function "better_supabase"."compare_eval_runs"(base uuid, candidate uuid, score_drop numeric default null, allow_mismatch boolean default false)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_base "better_supabase"."eval_runs"%rowtype;
  v_candidate "better_supabase"."eval_runs"%rowtype;
  v_base_summary jsonb;
  v_candidate_summary jsonb;
  v_mismatches jsonb;
begin
  select x.* into v_base from "better_supabase"."eval_runs" x where x."id" = compare_eval_runs.base;
  if not found then
    raise exception 'No eval run %', compare_eval_runs.base using errcode = 'P0002', hint = 'AI_EVAL_RUN_NOT_FOUND';
  end if;
  select x.* into v_candidate from "better_supabase"."eval_runs" x where x."id" = compare_eval_runs.candidate;
  if not found then
    raise exception 'No eval run %', compare_eval_runs.candidate using errcode = 'P0002', hint = 'AI_EVAL_RUN_NOT_FOUND';
  end if;
  if v_base."dataset_id" <> v_candidate."dataset_id" then
    raise exception 'Runs belong to different datasets' using errcode = '22023', hint = 'AI_EVAL_RUN_MISMATCH';
  end if;
  select coalesce(jsonb_agg(k.key order by k.key), '[]'::jsonb) into v_mismatches
  from (
    select c.key from unnest(array['temperature', 'topP', 'maxOutputTokens', 'seed']) as c(key)
    where v_base."config" -> c.key is distinct from v_candidate."config" -> c.key
    union all
    select 'split' where v_base."split" <> v_candidate."split"
    union all
    select 'scorers'
    where coalesce(v_base."scorer_hash", encode(extensions.digest(v_base."scorers"::text, 'sha256'), 'hex'))
      is distinct from coalesce(v_candidate."scorer_hash", encode(extensions.digest(v_candidate."scorers"::text, 'sha256'), 'hex'))
  ) k;
  if jsonb_array_length(v_mismatches) > 0 and not coalesce(compare_eval_runs.allow_mismatch, false) then
    raise exception 'The runs differ in %; pass allow_mismatch to compare them anyway', v_mismatches::text using errcode = '22023', hint = 'AI_EVAL_RUN_MISMATCH';
  end if;
  v_base_summary := "better_supabase"."eval_run_summary"(compare_eval_runs.base);
  v_candidate_summary := "better_supabase"."eval_run_summary"(compare_eval_runs.candidate);
  return (
    with joined as materialized (
      select coalesce(b."item_id", c."item_id") as item,
        b."passed" as base_passed, c."passed" as candidate_passed,
        (select avg((e.value ->> 'score')::numeric) from jsonb_each(b."scores") e) as base_score, (select avg((e.value ->> 'score')::numeric) from jsonb_each(c."scores") e) as candidate_score,
        b."output" as base_output, c."output" as candidate_output
      from (select * from "better_supabase"."eval_results" where "run_id" = compare_eval_runs.base) b
      full join (select * from "better_supabase"."eval_results" where "run_id" = compare_eval_runs.candidate) c on c."item_id" = b."item_id"
    ), tagged as (
      select j.*, case
        when j.base_passed is null or j.candidate_passed is null then 'missing'
        when j.base_passed and not j.candidate_passed then 'regression'
        when not j.base_passed and j.candidate_passed then 'improvement'
        when compare_eval_runs.score_drop is not null and j.base_score - j.candidate_score > compare_eval_runs.score_drop then 'regression'
        when compare_eval_runs.score_drop is not null and j.candidate_score - j.base_score > compare_eval_runs.score_drop then 'improvement'
        else 'unchanged' end as kind
      from joined j
    )
    select jsonb_build_object(
      'base', v_base_summary,
      'candidate', v_candidate_summary,
      'mismatches', v_mismatches,
      'pass_rate_delta', round(coalesce((v_candidate_summary ->> 'passRate')::numeric, 0) - coalesce((v_base_summary ->> 'passRate')::numeric, 0), 4),
      'regressions', coalesce(jsonb_agg(jsonb_build_object('item_id', t.item, 'base_score', t.base_score, 'candidate_score', t.candidate_score, 'base_output', t.base_output, 'candidate_output', t.candidate_output) order by t.item) filter (where t.kind = 'regression'), '[]'::jsonb),
      'improvements', coalesce(jsonb_agg(jsonb_build_object('item_id', t.item, 'base_score', t.base_score, 'candidate_score', t.candidate_score) order by t.item) filter (where t.kind = 'improvement'), '[]'::jsonb),
      'unchanged', count(*) filter (where t.kind = 'unchanged'),
      'missing', count(*) filter (where t.kind = 'missing')
    )
    from tagged t
  );
end;
$$;
revoke execute on function "better_supabase"."compare_eval_runs"(uuid, uuid, numeric, boolean) from public, anon, authenticated;
grant execute on function "better_supabase"."compare_eval_runs"(uuid, uuid, numeric, boolean) to service_role;

-- How well a scorer agrees with people, one row per check. scorer_hash is the
-- hash of the whole scorer description, so a changed rubric, threshold or judge
-- model starts without one.
create table "better_supabase"."eval_calibrations" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid,
  "scorer" jsonb not null constraint bsb_eval_calibrations_scorer_check check (jsonb_typeof("scorer") = 'object'),
  "scorer_hash" text not null,
  "items" integer not null constraint bsb_eval_calibrations_items_check check ("items" >= 1),
  "agreed" integer not null constraint bsb_eval_calibrations_check check ("agreed" >= 0 and "agreed" <= "items"),
  "false_passes" integer not null constraint bsb_eval_calibrations_false_passes_check check ("false_passes" >= 0),
  "false_fails" integer not null constraint bsb_eval_calibrations_false_fails_check check ("false_fails" >= 0),
  "agreement_bps" integer not null constraint bsb_eval_calibrations_agreement_bps_check check ("agreement_bps" >= 0 and "agreement_bps" <= 10000),
  "created_at" timestamptz not null default now()
);
create index "eval_calibrations_scorer_idx" on "better_supabase"."eval_calibrations" ("org_id", "scorer_hash", "created_at" desc);
alter table "better_supabase"."eval_calibrations" enable row level security;
revoke all on "better_supabase"."eval_calibrations" from public, anon, authenticated;
grant all on "better_supabase"."eval_calibrations" to service_role;

-- A monitor scores sample_bps of the finished ai-chat runs. It keeps no prompt
-- and no answer: the run holds those, under that chat's own access and
-- retention.
create table "better_supabase"."eval_monitors" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid,
  "name" text not null constraint bsb_eval_monitors_name_check check ("name" ~ '^[a-z0-9][a-z0-9_.:/-]{0,127}$'),
  "agent_id" text,
  "sample_bps" integer not null constraint bsb_eval_monitors_sample_bps_check check ("sample_bps" >= 1 and "sample_bps" <= 10000),
  "scorers" jsonb not null constraint bsb_eval_monitors_scorers_check check (jsonb_typeof("scorers") = 'array'),
  "alert_below_bps" integer constraint bsb_eval_monitors_alert_below_bps_check check ("alert_below_bps" >= 1 and "alert_below_bps" <= 10000),
  "window_size" integer not null default 100 constraint bsb_eval_monitors_window_size_check check ("window_size" >= 20 and "window_size" <= 1000),
  "enabled" boolean not null default true,
  "notified_status" text not null default 'ok' constraint bsb_eval_monitors_notified_status_check check ("notified_status" in ('ok', 'failing')),
  "created_at" timestamptz not null default now()
);
create unique index "bsb_eval_monitors_key" on "better_supabase"."eval_monitors" ((coalesce("org_id"::text, '')), "name");
create index "eval_monitors_tenant_idx" on "better_supabase"."eval_monitors" ("org_id");
alter table "better_supabase"."eval_monitors" enable row level security;
revoke all on "better_supabase"."eval_monitors" from public, anon, authenticated;
grant all on "better_supabase"."eval_monitors" to service_role;

create table "better_supabase"."eval_monitor_scores" (
  "monitor_id" uuid not null references "better_supabase"."eval_monitors" ("id") on delete cascade,
  "run_id" uuid not null,
  "scores" jsonb not null default '{}'::jsonb constraint bsb_eval_monitor_scores_scores_check check (jsonb_typeof("scores") = 'object'),
  "passed" boolean not null,
  "error" text,
  "created_at" timestamptz not null default now(),
  primary key ("monitor_id", "run_id")
);
create index "eval_monitor_scores_recent_idx" on "better_supabase"."eval_monitor_scores" ("monitor_id", "created_at" desc);
alter table "better_supabase"."eval_monitor_scores" enable row level security;
revoke all on "better_supabase"."eval_monitor_scores" from public, anon, authenticated;
grant all on "better_supabase"."eval_monitor_scores" to service_role;

-- Stores how a scorer did against human labels. labels is an array of objects
-- with expected (the person's verdict) and actual (the scorer's).
create or replace function "better_supabase"."record_eval_calibration"(scorer jsonb, labels jsonb, tenant uuid default null)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."eval_calibrations"%rowtype;
  v_items integer;
  v_false_passes integer;
  v_false_fails integer;
begin
  if jsonb_typeof(record_eval_calibration.scorer) is distinct from 'object' or jsonb_typeof(record_eval_calibration.labels) is distinct from 'array' then
    raise exception 'scorer must be a JSON object and labels a JSON array' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  if exists (
    select 1 from jsonb_array_elements(record_eval_calibration.labels) e
    where jsonb_typeof(e.value -> 'expected') is distinct from 'boolean' or jsonb_typeof(e.value -> 'actual') is distinct from 'boolean'
  ) or jsonb_array_length(record_eval_calibration.labels) = 0 then
    raise exception 'every label needs an expected and an actual verdict' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  select count(*),
    count(*) filter (where e.value -> 'actual' = 'true'::jsonb and e.value -> 'expected' = 'false'::jsonb),
    count(*) filter (where e.value -> 'actual' = 'false'::jsonb and e.value -> 'expected' = 'true'::jsonb)
  into v_items, v_false_passes, v_false_fails
  from jsonb_array_elements(record_eval_calibration.labels) e;
  insert into "better_supabase"."eval_calibrations" ("org_id", "scorer", "scorer_hash", "items", "agreed", "false_passes", "false_fails", "agreement_bps")
  values (record_eval_calibration.tenant, record_eval_calibration.scorer, encode(extensions.digest(record_eval_calibration.scorer::text, 'sha256'), 'hex'),
    v_items, v_items - v_false_passes - v_false_fails, v_false_passes, v_false_fails,
    floor((v_items - v_false_passes - v_false_fails) * 10000.0 / v_items)::integer)
  returning * into v_row;
  return jsonb_build_object('id', v_row."id", 'tenant_id', v_row."org_id", 'scorer', v_row."scorer", 'scorer_hash', v_row."scorer_hash", 'items', v_row."items", 'agreed', v_row."agreed", 'false_passes', v_row."false_passes", 'false_fails', v_row."false_fails", 'agreement_bps', v_row."agreement_bps", 'created_at', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."record_eval_calibration"(jsonb, jsonb, uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."record_eval_calibration"(jsonb, jsonb, uuid) to service_role;

-- The latest calibration of exactly this scorer that a tenant may use: its own
-- or the system's. Null when there is none.
create or replace function "better_supabase"."get_eval_calibration"(scorer jsonb, tenant uuid default null)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."eval_calibrations"%rowtype;
begin
  select x.* into v_row from "better_supabase"."eval_calibrations" x
  where x."scorer_hash" = encode(extensions.digest(get_eval_calibration.scorer::text, 'sha256'), 'hex')
    and (x."org_id" is null or x."org_id" = get_eval_calibration.tenant)
  order by x."created_at" desc limit 1;
  if not found then
    return null;
  end if;
  return jsonb_build_object('id', v_row."id", 'tenant_id', v_row."org_id", 'scorer', v_row."scorer", 'scorer_hash', v_row."scorer_hash", 'items', v_row."items", 'agreed', v_row."agreed", 'false_passes', v_row."false_passes", 'false_fails', v_row."false_fails", 'agreement_bps', v_row."agreement_bps", 'created_at', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."get_eval_calibration"(jsonb, uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."get_eval_calibration"(jsonb, uuid) to service_role;

-- Creates a monitor for a tenant's runs (every tenant's without one), or
-- changes the one with that name. A new threshold or scorer keeps its scores.
create or replace function "better_supabase"."upsert_eval_monitor"(name text, sample_bps integer, scorers jsonb, tenant uuid default null, agent text default null, alert_below_bps integer default null, window_size integer default 100, enabled boolean default true, calibration jsonb default null)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."eval_monitors"%rowtype;
begin
  if jsonb_typeof(upsert_eval_monitor.scorers) is distinct from 'array' or jsonb_array_length(upsert_eval_monitor.scorers) = 0 then
    raise exception 'scorers must be a JSON array with a scorer' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  if exists (
    select 1 from jsonb_array_elements(upsert_eval_monitor.scorers) e
    where e.value ->> 'kind' = 'llm_judge' and coalesce(e.value ->> 'judgeModel', '') = ''
  ) then
    raise exception 'An llm_judge scorer needs a judgeModel' using errcode = '22023', hint = 'AI_EVAL_JUDGE_INVALID';
  end if;
  if upsert_eval_monitor.calibration is not null then
    if jsonb_typeof(upsert_eval_monitor.calibration) <> 'object' or jsonb_typeof(upsert_eval_monitor.calibration -> 'minAgreementBps') is distinct from 'number' then
      raise exception 'calibration needs a minAgreementBps' using errcode = '22023', hint = 'AI_EVAL_INVALID';
    end if;
    if exists (
      select 1 from jsonb_array_elements(upsert_eval_monitor.scorers) e
      where e.value ->> 'kind' = 'llm_judge' and not exists (
        select 1 from (
          select k."agreement_bps" as agreement, k."items" as labelled
          from "better_supabase"."eval_calibrations" k
          where k."scorer_hash" = encode(extensions.digest(e.value::text, 'sha256'), 'hex')
            and (k."org_id" is null or k."org_id" = upsert_eval_monitor.tenant)
          order by k."created_at" desc limit 1
        ) latest
        where latest.agreement >= (upsert_eval_monitor.calibration ->> 'minAgreementBps')::numeric
          and latest.labelled >= coalesce((upsert_eval_monitor.calibration ->> 'minItems')::numeric, 20)
      )
    ) then
      raise exception 'An llm_judge scorer has no calibration that meets the requirement' using errcode = '22023', hint = 'AI_EVAL_JUDGE_UNCALIBRATED';
    end if;
  end if;
  insert into "better_supabase"."eval_monitors" ("org_id", "name", "agent_id", "sample_bps", "scorers", "alert_below_bps", "window_size", "enabled")
  values (upsert_eval_monitor.tenant, upsert_eval_monitor.name, upsert_eval_monitor.agent, upsert_eval_monitor.sample_bps, upsert_eval_monitor.scorers, upsert_eval_monitor.alert_below_bps, coalesce(upsert_eval_monitor.window_size, 100), coalesce(upsert_eval_monitor.enabled, true))
  on conflict ((coalesce("org_id"::text, '')), "name") do update set
    "agent_id" = excluded."agent_id", "sample_bps" = excluded."sample_bps", "scorers" = excluded."scorers",
    "alert_below_bps" = excluded."alert_below_bps", "window_size" = excluded."window_size", "enabled" = excluded."enabled"
  returning * into v_row;
  return jsonb_build_object('id', v_row."id", 'tenant_id', v_row."org_id", 'name', v_row."name", 'agent_id', v_row."agent_id", 'sample_bps', v_row."sample_bps", 'scorers', v_row."scorers", 'alert_below_bps', v_row."alert_below_bps", 'window_size', v_row."window_size", 'enabled', v_row."enabled", 'notified_status', v_row."notified_status", 'created_at', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."upsert_eval_monitor"(text, integer, jsonb, uuid, text, integer, integer, boolean, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."upsert_eval_monitor"(text, integer, jsonb, uuid, text, integer, integer, boolean, jsonb) to service_role;

create or replace function "better_supabase"."get_eval_monitor"(monitor uuid)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."eval_monitors"%rowtype;
begin
  select x.* into v_row from "better_supabase"."eval_monitors" x where x."id" = get_eval_monitor.monitor;
  if not found then
    return null;
  end if;
  return jsonb_build_object('id', v_row."id", 'tenant_id', v_row."org_id", 'name', v_row."name", 'agent_id', v_row."agent_id", 'sample_bps', v_row."sample_bps", 'scorers', v_row."scorers", 'alert_below_bps', v_row."alert_below_bps", 'window_size', v_row."window_size", 'enabled', v_row."enabled", 'notified_status', v_row."notified_status", 'created_at', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."get_eval_monitor"(uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."get_eval_monitor"(uuid) to service_role;

-- A tenant's monitors (the system's without one), by name.
create or replace function "better_supabase"."list_eval_monitors"(tenant uuid default null, max_rows integer default 200)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_column
begin
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', p."id", 'tenant_id', p."org_id", 'name', p."name", 'agent_id', p."agent_id", 'sample_bps', p."sample_bps", 'scorers', p."scorers", 'alert_below_bps', p."alert_below_bps", 'window_size', p."window_size", 'enabled', p."enabled", 'notified_status', p."notified_status", 'created_at', p."created_at") order by p."name", p."id"), '[]'::jsonb)
    from (
      select x.* from "better_supabase"."eval_monitors" x
      where coalesce(x."org_id"::text, '') = coalesce(list_eval_monitors.tenant::text, '')
      order by x."name", x."id"
      limit least(greatest(coalesce(list_eval_monitors.max_rows, 200), 1), 1000)
    ) p
  );
end;
$$;
revoke execute on function "better_supabase"."list_eval_monitors"(uuid, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."list_eval_monitors"(uuid, integer) to service_role;

-- Needs the ai-chat block with the parent of each message.
create or replace function "better_supabase"."list_eval_monitor_samples"(monitor uuid, max_rows integer default 50)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
begin
  raise exception 'list_eval_monitor_samples needs the ai-chat block' using errcode = '55000', hint = 'AI_EVAL_MONITOR_UNAVAILABLE';
end;
$$;
revoke execute on function "better_supabase"."list_eval_monitor_samples"(uuid, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."list_eval_monitor_samples"(uuid, integer) to service_role;

-- Stores the scores of one run. A retry replaces them. The run passes when
-- there is no error and every scorer passed.
create or replace function "better_supabase"."record_eval_monitor_score"(monitor uuid, run uuid, scores jsonb default '{}'::jsonb, error text default null)
returns void
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_scores jsonb := coalesce(record_eval_monitor_score.scores, '{}'::jsonb);
begin
  if not exists (select 1 from "better_supabase"."eval_monitors" x where x."id" = record_eval_monitor_score.monitor) then
    raise exception 'No eval monitor %', record_eval_monitor_score.monitor using errcode = 'P0002', hint = 'AI_EVAL_MONITOR_NOT_FOUND';
  end if;
  if jsonb_typeof(v_scores) <> 'object' then
    raise exception 'scores must be a JSON object' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  insert into "better_supabase"."eval_monitor_scores" ("monitor_id", "run_id", "scores", "passed", "error")
  values (record_eval_monitor_score.monitor, record_eval_monitor_score.run, v_scores,
    record_eval_monitor_score.error is null and not exists (select 1 from jsonb_each(v_scores) e where (e.value ->> 'passed') is distinct from 'true'),
    record_eval_monitor_score.error)
  on conflict ("monitor_id", "run_id") do update set
    "scores" = excluded."scores", "passed" = excluded."passed", "error" = excluded."error";
end;
$$;
revoke execute on function "better_supabase"."record_eval_monitor_score"(uuid, uuid, jsonb, text) from public, anon, authenticated;
grant execute on function "better_supabase"."record_eval_monitor_score"(uuid, uuid, jsonb, text) to service_role;

-- The pass rate over a monitor's latest window_size scored runs. A run whose
-- scoring failed counts as errored and not toward the rate. status is pending
-- below 20 scores, failing under alert_below_bps and ok otherwise.
create or replace function "better_supabase"."get_eval_monitor_health"(monitor uuid)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_monitor "better_supabase"."eval_monitors"%rowtype;
  v_scored integer;
  v_passed integer;
  v_errored integer;
  v_rate integer;
begin
  select x.* into v_monitor from "better_supabase"."eval_monitors" x where x."id" = get_eval_monitor_health.monitor;
  if not found then
    raise exception 'No eval monitor %', get_eval_monitor_health.monitor using errcode = 'P0002', hint = 'AI_EVAL_MONITOR_NOT_FOUND';
  end if;
  select count(*) filter (where w."error" is null), count(*) filter (where w."passed"), count(*) filter (where w."error" is not null)
  into v_scored, v_passed, v_errored
  from (
    select x.* from "better_supabase"."eval_monitor_scores" x where x."monitor_id" = v_monitor."id"
    order by x."created_at" desc limit v_monitor."window_size"
  ) w;
  v_rate := case when v_scored > 0 then floor(v_passed * 10000.0 / v_scored)::integer end;
  return jsonb_build_object(
    'scored', v_scored,
    'passed', v_passed,
    'errored', v_errored,
    'pass_rate_bps', v_rate,
    'status', case
      when v_scored < 20 then 'pending'
      when v_monitor."alert_below_bps" is not null and v_rate < v_monitor."alert_below_bps" then 'failing'
      else 'ok' end,
    'notified_status', v_monitor."notified_status"
  );
end;
$$;
revoke execute on function "better_supabase"."get_eval_monitor_health"(uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."get_eval_monitor_health"(uuid) to service_role;

-- Records that people were told about a monitor's status, so a job that was
-- stopped before it could tell them tries again.
create or replace function "better_supabase"."acknowledge_eval_monitor_status"(monitor uuid, status text)
returns void
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
begin
  if acknowledge_eval_monitor_status.status not in ('ok', 'failing') then
    raise exception 'status must be ok or failing' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  update "better_supabase"."eval_monitors" x set "notified_status" = acknowledge_eval_monitor_status.status
  where x."id" = acknowledge_eval_monitor_status.monitor;
  if not found then
    raise exception 'No eval monitor %', acknowledge_eval_monitor_status.monitor using errcode = 'P0002', hint = 'AI_EVAL_MONITOR_NOT_FOUND';
  end if;
end;
$$;
revoke execute on function "better_supabase"."acknowledge_eval_monitor_status"(uuid, text) from public, anon, authenticated;
grant execute on function "better_supabase"."acknowledge_eval_monitor_status"(uuid, text) to service_role;

-- ==== tenant column renamed: data supabase/better-supabase-data/900_better_supabase_182_ai_evals.sql
-- better-supabase module: ai-evals
-- @bsb-block-data ai-evals
-- @bsb-hash sha256:897a6593f7fe28e47e0970dc6530a04a5c0600f6d6d4131e3fcad3d00556f8be
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('ai-evals', 3, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();
