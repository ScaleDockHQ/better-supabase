import type { BlockSqlContext } from "../context.ts";

import { sqlString } from "../../core/template.ts";
import { loadRecordUnguarded } from "../record-guard.ts";
import { conflict, fail, SERVICE_CALLER, serviceGrant } from "../shared.ts";

/** Lease heartbeats, reference rows and the entity list an override can call. */
export function importLifecycleSql(
  ctx: BlockSqlContext,
  entities: readonly string[],
): string {
  const listed = entities.map((entity) => sqlString(entity)).join(", ");
  const fn = (name: string): string => ctx.fn(name);
  const runs = ctx.table("runs");
  const r = (column: string): string => ctx.col("runs", column);
  const refs = `${ctx.schema}.${ctx.tableName("refs").name}`;
  const refTenant = ctx.col("refs", "tenant");

  return `
create or replace function ${fn("heartbeat_import_run")}(run uuid, seconds integer default 30)
returns timestamptz
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_until timestamptz;
begin
  if not (${SERVICE_CALLER}) then
    ${fail("IMPORT_FORBIDDEN", "only the service role can heartbeat an import")}
  end if;
  update ${runs} r set ${r("heartbeatAt")} = now(), ${r("leaseUntil")} = now() + make_interval(secs => greatest(heartbeat_import_run.seconds, 1))
  where r.${r("id")} = heartbeat_import_run.run and r.${r("status")} = 'running'
  returning r.${r("leaseUntil")} into v_until;
  if v_until is null then
    ${conflict("IMPORT_RUN_NOT_RUNNING", "the import is not running")}
  end if;
  return v_until;
end;
$$;
${serviceGrant(`${fn("heartbeat_import_run")}(uuid, integer)`)}

create or replace function ${fn("import_ensure_ref")}(tenant ${ctx.idType}, kind text, key text, defaults jsonb default '{}'::jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_id uuid;
  v_created boolean := false;
begin
  if not (${SERVICE_CALLER}) then
    ${fail("IMPORT_FORBIDDEN", "only the service role can ensure an import ref")}
  end if;
  if import_ensure_ref.kind is null or import_ensure_ref.key is null or import_ensure_ref.key = '' then
    ${fail("IMPORT_ITEM_INVALID", "a ref needs a kind and a key", "22023")}
  end if;
  select r."id" into v_id from ${refs} r
  where r.${refTenant} = import_ensure_ref.tenant and r."kind" = import_ensure_ref.kind and lower(r."key") = lower(import_ensure_ref.key);
  if v_id is null then
    insert into ${refs} (${refTenant}, "kind", "key", "payload")
    values (import_ensure_ref.tenant, import_ensure_ref.kind, import_ensure_ref.key, coalesce(import_ensure_ref.defaults, '{}'::jsonb))
    on conflict (${refTenant}, "kind", "key") do nothing
    returning "id" into v_id;
    v_created := v_id is not null;
    if v_id is null then
      select r."id" into v_id from ${refs} r
      where r.${refTenant} = import_ensure_ref.tenant and r."kind" = import_ensure_ref.kind and lower(r."key") = lower(import_ensure_ref.key);
    end if;
  end if;
  return jsonb_build_object(
    'id', v_id,
    'created', v_created,
    'warnings', case when v_created then jsonb_build_array(jsonb_build_object('code', 'IMPORT_REF_CREATED', 'kind', import_ensure_ref.kind, 'key', import_ensure_ref.key)) else '[]'::jsonb end
  );
end;
$$;
${serviceGrant(`${fn("import_ensure_ref")}(${ctx.idType}, text, text, jsonb)`)}

create or replace function ${fn("import_entities")}()
returns text[]
language sql
stable
security invoker
set search_path = ''
as $$ select array[${listed === "" ? "" : listed}]::text[] $$;
${serviceGrant(`${fn("import_entities")}()`)}
`;
}

/** Realigns stored stamps and owned hashes to the current subject. */
export function rebaseImportSql(
  ctx: BlockSqlContext,
  stamp: string,
  owned: string,
): string {
  const fn = (name: string): string => ctx.fn(name);
  const records = ctx.table("records");
  const column = (name: string): string => ctx.col("records", name);

  return `
create or replace function ${fn("rebase_import_records")}(tenant ${ctx.idType}, source text, entities text[] default null, keys text[] default null)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_count integer;
begin
  if not (${SERVICE_CALLER}) then
    ${fail("IMPORT_FORBIDDEN", "only the service role can rebase import records")}
  end if;
  update ${records} x
  set ${column("subjectUpdatedAt")} = coalesce((${stamp}), x.${column("subjectUpdatedAt")}),
      ${column("ownedHash")} = coalesce((${owned}), x.${column("ownedHash")})
  where x.${column("tenant")} = rebase_import_records.tenant
    and x.${column("source")} = rebase_import_records.source
    and (rebase_import_records.entities is null or x.${column("entity")} = any (rebase_import_records.entities))
    and (rebase_import_records.keys is null or x.${column("externalKey")} = any (rebase_import_records.keys));
  get diagnostics v_count = row_count;
  return v_count;
end;
$$;
${serviceGrant(`${fn("rebase_import_records")}(${ctx.idType}, text, text[], text[])`)}
`;
}

/** Turns import mode on for the rest of the transaction (service role). */
export function beginImportSessionSql(
  ctx: BlockSqlContext,
  eventsPolicy: string,
  auditMode: string,
): string {
  const runs = ctx.table("runs");
  const r = (column: string): string => ctx.col("runs", column);

  return `-- Turns import mode on for the rest of the transaction (ADR 0141): the outbox
-- applies the imports.events policy, the audit log tags entries as
-- integration with the correlation id import:<run> (imports.audit decides rows
-- or one summary per entity) and ctx.importing() guards skip their side
-- effects. The setting is transaction-local and better_supabase.import_run()
-- only reports it to the service role, so no user session can turn it on.
create or replace function ${ctx.fn("begin_import_session")}(run uuid)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_status text;
begin
  if not (${SERVICE_CALLER}) then
    ${fail("IMPORT_FORBIDDEN", "only the service role can begin an import session")}
  end if;
  ${loadRecordUnguarded(`select r.${r("status")}::text into v_status from ${runs} r where r.${r("id")} = begin_import_session.run;`, fail("IMPORT_NOT_FOUND", "import not found", "P0002"), "service caller")}
  if v_status <> 'running' then
    ${conflict("IMPORT_RUN_NOT_RUNNING", "the import is not running")}
  end if;
  perform set_config('better_supabase.import_run', begin_import_session.run::text, true);
  perform set_config('better_supabase.correlation_id', 'import:' || begin_import_session.run::text, true);
  perform set_config('better_supabase.import_events', ${eventsPolicy}, true);
  perform set_config('better_supabase.import_audit', '${auditMode}', true);
  return begin_import_session.run;
end;
$$;
${serviceGrant(`${ctx.fn("begin_import_session")}(uuid)`)}`;
}
