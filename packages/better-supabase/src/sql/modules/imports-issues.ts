import type { BlockSqlContext } from "../context.ts";

import { recordGuard } from "../record-guard.ts";
import {
  fail,
  lockTable,
  SERVICE_CALLER,
  serviceGrant,
  userGrant,
} from "../shared.ts";

/**
 * The guard of a function that loads an import run by id: a caller outside the
 * run's organization gets the not-found error a missing run gets, a member
 * without the manage permission gets `IMPORT_FORBIDDEN`.
 */
export function importRunGuard(
  ctx: BlockSqlContext,
  options: {
    readonly tenant: string;
    readonly manage: string;
    readonly service: string;
    readonly forbidden: string;
  },
): string {
  return recordGuard({
    scope: ctx.scope,
    tenant: options.tenant,
    read: { test: (id) => `${id} in (select ${ctx.scope.members()})` },
    write: options.manage,
    service: options.service,
    missing: fail("IMPORT_NOT_FOUND", "import not found", "P0002"),
    forbidden: fail("IMPORT_FORBIDDEN", options.forbidden),
  });
}

export const ISSUES = (ctx: BlockSqlContext): string =>
  `${ctx.schema}.${ctx.tableName("issues").name}`;

const issueTenant = (ctx: BlockSqlContext): string =>
  ctx.col("issues", "tenant");

/** The issues table, created with the other import tables. */
export function importIssuesTable(ctx: BlockSqlContext): string {
  const table = ISSUES(ctx);

  return `
create table if not exists ${table} (
  "id" uuid primary key default gen_random_uuid(),
  "run_id" uuid not null,
  ${issueTenant(ctx)} ${ctx.idType} not null,
  "source" text not null,
  "entity" text not null,
  "key" text not null,
  "kind" text not null,
  "code" text not null,
  "message" text not null,
  "created_at" timestamptz not null default now(),
  "resolved_at" timestamptz,
  constraint import_run_issues_kind check ("kind" in ('conflict', 'error', 'warning'))
);
create index if not exists import_run_issues_open_idx
  on ${table} (${issueTenant(ctx)}, "source", "entity", "key")
  where "resolved_at" is null;
create index if not exists import_run_issues_run_idx
  on ${table} ("run_id", "entity", "created_at", "id");
create index if not exists import_run_issues_page_idx
  on ${table} ("run_id", "created_at", "id");
${lockTable(table)}
`;
}

/** Records one issue and clears open issues for a key the run applied. */
export function importIssueHelpers(
  ctx: BlockSqlContext,
  manage: string,
): string {
  const fn = (name: string): string => ctx.fn(name);
  const table = ISSUES(ctx);
  const runs = ctx.table("runs");
  const records = ctx.table("records");
  const r = (column: string): string => ctx.col("runs", column);
  const x = (column: string): string => ctx.col("records", column);

  return `
create or replace function ${fn("import_note_issue")}(run uuid, entity text, key text, kind text, code text, message text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tenant ${ctx.idType};
  v_source text;
begin
  select r.${r("tenant")}, r.${r("source")} into v_tenant, v_source
  from ${runs} r where r.${r("id")} = import_note_issue.run;
  if v_tenant is null or import_note_issue.key is null or import_note_issue.key = '' then
    return;
  end if;
  insert into ${table} ("run_id", ${issueTenant(ctx)}, "source", "entity", "key", "kind", "code", "message")
  values (import_note_issue.run, v_tenant, v_source, import_note_issue.entity, import_note_issue.key, import_note_issue.kind, import_note_issue.code, import_note_issue.message);
end;
$$;

create or replace function ${fn("import_note_warnings")}(run uuid, entity text, warnings jsonb)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_warning jsonb;
begin
  if jsonb_typeof(import_note_warnings.warnings) is distinct from 'array' then
    return;
  end if;
  for v_warning in select value from jsonb_array_elements(import_note_warnings.warnings) loop
    perform ${fn("import_note_issue")}(
      import_note_warnings.run,
      import_note_warnings.entity,
      coalesce(v_warning ->> 'key', ''),
      'warning',
      coalesce(v_warning ->> 'code', 'IMPORT_WARNING'),
      coalesce(v_warning ->> 'message', '')
    );
  end loop;
end;
$$;
revoke execute on function ${fn("import_note_issue")}(uuid, text, text, text, text, text) from public, anon, authenticated;
revoke execute on function ${fn("import_note_warnings")}(uuid, text, jsonb) from public, anon, authenticated;
-- process_import_dry_run (security invoker, service role) re-records a dry
-- run's issues after its rollback.
grant execute on function ${fn("import_note_issue")}(uuid, text, text, text, text, text) to service_role;
grant execute on function ${fn("import_note_warnings")}(uuid, text, jsonb) to service_role;

create or replace function ${fn("import_clear_issues")}(run uuid, entity text, key text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tenant ${ctx.idType};
  v_source text;
begin
  select r.${r("tenant")}, r.${r("source")} into v_tenant, v_source
  from ${runs} r where r.${r("id")} = import_clear_issues.run;
  if v_tenant is null then
    return;
  end if;
  update ${table} i set "resolved_at" = now()
  where i.${issueTenant(ctx)} = v_tenant and i."source" = v_source
    and i."entity" = import_clear_issues.entity and i."key" = import_clear_issues.key
    and i."resolved_at" is null;
end;
$$;
revoke execute on function ${fn("import_clear_issues")}(uuid, text, text) from public, anon, authenticated;

-- Pages the issues of one run by keyset on (created_at, id): pass the previous page's next_cursor as
-- after. row_offset still works when after is null. The total counts at most 10,000 rows and is
-- null on a keyset page, so a caller keeps the one it read on the first page.
create or replace function ${fn("list_import_issues")}(run uuid, entity text default null, row_limit integer default 50, row_offset integer default 0, after text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_tenant ${ctx.idType};
  v_limit integer := least(greatest(coalesce(list_import_issues.row_limit, 50), 1), 200);
  v_after_at timestamptz;
  v_after_id uuid;
  v_total integer;
  v_rows jsonb;
  v_next text;
  v_found integer;
begin
  select r.${r("tenant")} into v_tenant from ${runs} r where r.${r("id")} = list_import_issues.run;
  if v_tenant is null then
    ${fail("IMPORT_NOT_FOUND", "import not found", "P0002")}
  end if;
  ${importRunGuard(ctx, { tenant: "v_tenant", manage, service: SERVICE_CALLER, forbidden: "not allowed to list import issues" })}
  if list_import_issues.after is not null then
    begin
      v_after_at := split_part(convert_from(decode(translate(list_import_issues.after, '-_.', '+/='), 'base64'), 'utf8'), '|', 1)::timestamptz;
      v_after_id := split_part(convert_from(decode(translate(list_import_issues.after, '-_.', '+/='), 'base64'), 'utf8'), '|', 2)::uuid;
    exception when others then
      ${fail("IMPORT_ITEM_INVALID", "after is not a cursor of this list", "22023")}
    end;
  else
    select count(*) into v_total from (
      select 1 from ${table} i
      where i."run_id" = list_import_issues.run
        and (list_import_issues.entity is null or i."entity" = list_import_issues.entity)
      limit 10001
    ) c;
  end if;
  select coalesce(jsonb_agg(to_jsonb(t) - 'id' - 'n' order by t."created_at", t."id") filter (where t."n" <= v_limit), '[]'::jsonb),
    count(*),
    max(translate(encode(convert_to(t."created_at"::text || '|' || t."id"::text, 'utf8'), 'base64'), '+/=', '-_.')) filter (where t."n" = v_limit)
  into v_rows, v_found, v_next
  from (
    select p.*, row_number() over (order by p."created_at", p."id") as "n"
    from (
      select i."id", i."entity", i."key", i."kind", i."code", i."message", i."created_at", i."resolved_at"
      from ${table} i
      where i."run_id" = list_import_issues.run
        and (list_import_issues.entity is null or i."entity" = list_import_issues.entity)
        and (v_after_at is null or (i."created_at", i."id") > (v_after_at, v_after_id))
      order by i."created_at", i."id"
      limit v_limit + 1
      offset case when list_import_issues.after is null then greatest(coalesce(list_import_issues.row_offset, 0), 0) else 0 end
    ) p
  ) t;
  return jsonb_build_object(
    'rows', v_rows,
    'total', case when v_total is null then null else least(v_total, 10000) end,
    'capped', coalesce(v_total > 10000, false),
    'next_cursor', case when v_found > v_limit then v_next else null end
  );
end;
$$;
${userGrant(`${fn("list_import_issues")}(uuid, text, integer, integer, text)`)}

-- Every conflict of one run, paged by keyset on (created_at, id), where a batch's
-- conflictKeys stops at 100. Pass the previous page's next_cursor as after.
create or replace function ${fn("list_import_conflicts")}(run uuid, entity text default null, after text default null, row_limit integer default 100)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_tenant ${ctx.idType};
  v_limit integer := least(greatest(coalesce(list_import_conflicts.row_limit, 100), 1), 1000);
  v_after_at timestamptz;
  v_after_id uuid;
  v_rows jsonb;
  v_found integer;
  v_next text;
begin
  select r.${r("tenant")} into v_tenant from ${runs} r where r.${r("id")} = list_import_conflicts.run;
  if v_tenant is null then
    ${fail("IMPORT_NOT_FOUND", "import not found", "P0002")}
  end if;
  ${importRunGuard(ctx, { tenant: "v_tenant", manage, service: SERVICE_CALLER, forbidden: "not allowed to list import conflicts" })}
  if list_import_conflicts.after is not null then
    begin
      v_after_at := split_part(convert_from(decode(translate(list_import_conflicts.after, '-_.', '+/='), 'base64'), 'utf8'), '|', 1)::timestamptz;
      v_after_id := split_part(convert_from(decode(translate(list_import_conflicts.after, '-_.', '+/='), 'base64'), 'utf8'), '|', 2)::uuid;
    exception when others then
      ${fail("IMPORT_ITEM_INVALID", "after is not a cursor of this list", "22023")}
    end;
  end if;
  select coalesce(jsonb_agg(jsonb_build_object('entity', t."entity", 'key', t."key", 'code', t."code", 'message', t."message", 'createdAt', t."created_at", 'resolvedAt', t."resolved_at") order by t."created_at", t."id") filter (where t."n" <= v_limit), '[]'::jsonb),
    count(*),
    max(translate(encode(convert_to(t."created_at"::text || '|' || t."id"::text, 'utf8'), 'base64'), '+/=', '-_.')) filter (where t."n" = v_limit)
  into v_rows, v_found, v_next
  from (
    select p.*, row_number() over (order by p."created_at", p."id") as "n"
    from (
      select i."id", i."entity", i."key", i."code", i."message", i."created_at", i."resolved_at"
      from ${table} i
      where i."run_id" = list_import_conflicts.run and i."kind" = 'conflict'
        and (list_import_conflicts.entity is null or i."entity" = list_import_conflicts.entity)
        and (v_after_at is null or (i."created_at", i."id") > (v_after_at, v_after_id))
      order by i."created_at", i."id"
      limit v_limit + 1
    ) p
  ) t;
  return jsonb_build_object('rows', v_rows, 'next_cursor', case when v_found > v_limit then v_next else null end);
end;
$$;
${userGrant(`${fn("list_import_conflicts")}(uuid, text, text, integer)`)}

-- Counts and the changed fields of a dry run, paged by position in the diff: pass the previous
-- page's next_cursor as after. row_offset still works when after is null.
create or replace function ${fn("list_import_diff")}(run uuid, entity text default null, row_limit integer default 50, row_offset integer default 0, after text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_tenant ${ctx.idType};
  v_counts jsonb;
  v_diff jsonb;
  v_limit integer := least(greatest(coalesce(list_import_diff.row_limit, 50), 1), 200);
  v_after integer := 0;
  v_rows jsonb;
  v_found integer;
  v_next text;
begin
  select r.${r("tenant")}, r.${r("counts")}, r.${r("diff")} into v_tenant, v_counts, v_diff from ${runs} r where r.${r("id")} = list_import_diff.run;
  if v_tenant is null then
    ${fail("IMPORT_NOT_FOUND", "import not found", "P0002")}
  end if;
  ${importRunGuard(ctx, { tenant: "v_tenant", manage, service: SERVICE_CALLER, forbidden: "not allowed to list the import diff" })}
  if list_import_diff.after is not null then
    if list_import_diff.after !~ '^[0-9]{1,9}$' then
      ${fail("IMPORT_ITEM_INVALID", "after is not a cursor of this list", "22023")}
    end if;
    v_after := list_import_diff.after::integer;
  end if;
  select coalesce(jsonb_agg(d.value order by d.ord) filter (where d.n <= v_limit), '[]'::jsonb),
    count(*),
    max(d.ord::text) filter (where d.n = v_limit)
  into v_rows, v_found, v_next
  from (
    select p.value, p.ord, row_number() over (order by p.ord) as n
    from (
      select e.value, e.ord
      from jsonb_array_elements(coalesce(v_diff, '[]'::jsonb)) with ordinality e(value, ord)
      where e.ord > v_after
        and (list_import_diff.entity is null or e.value ->> 'entity' = list_import_diff.entity)
      order by e.ord
      offset case when list_import_diff.after is null then greatest(coalesce(list_import_diff.row_offset, 0), 0) else 0 end
      limit v_limit + 1
    ) p
  ) d;
  return jsonb_build_object(
    'counts', case when list_import_diff.entity is null then v_counts else coalesce(v_counts -> list_import_diff.entity, '{}'::jsonb) end,
    'rows', v_rows,
    'next_cursor', case when v_found > v_limit then v_next else null end
  );
end;
$$;
${userGrant(`${fn("list_import_diff")}(uuid, text, integer, integer, text)`)}

create or replace function ${fn("resolve_import_conflict")}(tenant ${ctx.idType}, source text, entity text, key text, action text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_resolved integer;
begin
  if not (${SERVICE_CALLER} or ${ctx.scope.can("resolve_import_conflict.tenant", manage)}) then
    ${fail("IMPORT_FORBIDDEN", "not allowed to resolve an import conflict")}
  end if;
  if resolve_import_conflict.action = 'keep' then
    update ${records} x set ${x("subjectUpdatedAt")} = now()
    where x.${x("tenant")} = resolve_import_conflict.tenant
      and x.${x("source")} = resolve_import_conflict.source
      and x.${x("entity")} = resolve_import_conflict.entity
      and x.${x("externalKey")} = resolve_import_conflict.key;
  elsif resolve_import_conflict.action = 'overwrite' then
    update ${records} x set ${x("subjectUpdatedAt")} = null, ${x("ownedHash")} = null
    where x.${x("tenant")} = resolve_import_conflict.tenant
      and x.${x("source")} = resolve_import_conflict.source
      and x.${x("entity")} = resolve_import_conflict.entity
      and x.${x("externalKey")} = resolve_import_conflict.key;
  else
    ${fail("IMPORT_ITEM_INVALID", "action must be keep or overwrite", "22023")}
  end if;
  update ${table} i set "resolved_at" = now()
  where i.${issueTenant(ctx)} = resolve_import_conflict.tenant
    and i."source" = resolve_import_conflict.source
    and i."entity" = resolve_import_conflict.entity
    and i."key" = resolve_import_conflict.key
    and i."kind" = 'conflict'
    and i."resolved_at" is null;
  get diagnostics v_resolved = row_count;
  return jsonb_build_object('action', resolve_import_conflict.action, 'resolved', v_resolved);
end;
$$;
${serviceGrant(`${fn("resolve_import_conflict")}(${ctx.idType}, text, text, text, text)`)}
${userGrant(`${fn("resolve_import_conflict")}(${ctx.idType}, text, text, text, text)`)}
`;
}

/** Open issue counts for one run, for the list payload. */
export function importIssueCounts(ctx: BlockSqlContext, runId: string): string {
  const table = ISSUES(ctx);

  return `(
    select jsonb_build_object(
      'conflict', count(*) filter (where i."kind" = 'conflict' and i."resolved_at" is null),
      'error', count(*) filter (where i."kind" = 'error' and i."resolved_at" is null),
      'warning', count(*) filter (where i."kind" = 'warning' and i."resolved_at" is null)
    )
    from ${table} i
    where i."run_id" = ${runId}
  )`;
}
