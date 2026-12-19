import type { Queryable } from "./typegen.ts";
import type {
  CatalogPolicy,
  CatalogTrigger,
  ExtrasFunction,
  ExtrasHook,
  ExtrasHookFunction,
  ExtrasTable,
  ForeignKeyAction,
  InventoryFunction,
  SnapshotBucket,
  SnapshotExtras,
} from "./types.ts";

import { triggerFills } from "./trigger-fills.ts";

/**
 * Catalog details `@supabase/postgrest-typegen` leaves out: named unique and
 * CHECK constraints, foreign key actions, ordered primary keys, indexes,
 * policies, triggers, grants, buckets and the realtime publication.
 * postgrest-typegen keeps them out of scope (supabase/sdk#403).
 *
 * The SQL takes no bind parameters because `Queryable.query` passes only a
 * query string (it matches postgrest-typegen's signature); schema names are
 * inlined as escaped literals. The Management API query endpoints accept a
 * `parameters` array, so this can move to bind parameters once `Queryable`
 * carries them for both the `pg` and the Management API sources.
 */
const literalArray = (values: readonly string[]): string =>
  `array[${values.map((value) => `'${value.replaceAll("'", "''")}'`).join(", ")}]::text[]`;

/** Row estimate from which a table counts as large in the snapshot. */
export const LARGE_TABLE_ROWS = 10_000;

const RELATIONS = (schemas: string) => `
select c.oid::int8 as id, n.nspname as schema, c.relname as name,
  c.reltuples >= ${LARGE_TABLE_ROWS} as large,
  (select pn.nspname || '.' || pc.relname from pg_inherits i
    join pg_class pc on pc.oid = i.inhparent
    join pg_namespace pn on pn.oid = pc.relnamespace
    where i.inhrelid = c.oid and c.relispartition) as partition_of
from pg_class c
join pg_namespace n on n.oid = c.relnamespace
where n.nspname = any(${schemas}) and c.relkind in ('r', 'p', 'v', 'm', 'f')
order by 2, 3`;

const CONSTRAINTS = (schemas: string) => `
select con.conrelid::int8 as table_id, con.conname as name, con.contype as type,
  array(select a.attname from unnest(con.conkey) with ordinality k(attnum, ord)
    join pg_attribute a on a.attrelid = con.conrelid and a.attnum = k.attnum order by k.ord)::text[] as columns,
  con.confdeltype as on_delete, con.confupdtype as on_update,
  con.condeferrable as deferrable, con.condeferred as deferred,
  con.confmatchtype as match_type,
  pg_get_constraintdef(con.oid) as definition
from pg_constraint con
join pg_class c on c.oid = con.conrelid
join pg_namespace n on n.oid = c.relnamespace
where n.nspname = any(${schemas}) and con.contype in ('p', 'u', 'f', 'c')
order by 1, 2`;

const INDEXES = (schemas: string) => `
select ix.indrelid::int8 as table_id, i.relname as name,
  ix.indisunique as unique, ix.indisprimary as primary,
  (ix.indpred is not null or 0 = any(ix.indkey::int2[])) as partial,
  am.amname as method, pg_get_expr(ix.indpred, ix.indrelid) as predicate,
  case when exists (
    select 1 from unnest((ix.indkey::int2[])[0:ix.indnkeyatts - 1]) with ordinality k(attnum, ord)
    left join pg_attribute a on a.attrelid = ix.indrelid and a.attnum = k.attnum
    where pg_get_indexdef(ix.indexrelid, k.ord::int, true) is distinct from quote_ident(a.attname)
  ) then array(select pg_get_indexdef(ix.indexrelid, k::int, true) from generate_series(1, ix.indnkeyatts) k)::text[] end as keys,
  array(select a.attname from unnest((ix.indkey::int2[])[0:ix.indnkeyatts - 1]) with ordinality k(attnum, ord)
    join pg_attribute a on a.attrelid = ix.indrelid and a.attnum = k.attnum order by k.ord)::text[] as columns
from pg_index ix
join pg_class i on i.oid = ix.indexrelid
join pg_am am on am.oid = i.relam
join pg_class c on c.oid = ix.indrelid
join pg_namespace n on n.oid = c.relnamespace
where n.nspname = any(${schemas}) and ix.indisvalid
order by 1, 2`;

const POLICIES = (schemas: string) => `
select c.oid::int8 as table_id, p.policyname as name,
  (p.permissive = 'PERMISSIVE') as permissive, p.roles::text[] as roles, lower(p.cmd) as command,
  p.qual as using_expr, p.with_check as check_expr,
  array(
    select distinct fn.nspname || '.' || pr.proname
    from pg_policy pol
    join pg_depend d on d.classid = 'pg_policy'::regclass and d.objid = pol.oid
      and d.refclassid = 'pg_proc'::regclass
    join pg_proc pr on pr.oid = d.refobjid
    join pg_namespace fn on fn.oid = pr.pronamespace
    where pol.polrelid = c.oid and pol.polname = p.policyname
    order by 1
  )::text[] as functions
from pg_policies p
join pg_namespace n on n.nspname = p.schemaname
join pg_class c on c.relnamespace = n.oid and c.relname = p.tablename
where p.schemaname = any(${schemas})
order by 1, 2`;

// Functions policies call (in any schema). In the exposed schemas, also the
// security definer functions /rpc can call (not trigger functions) and the
// functions with `set` options other than `search_path`.
const FUNCTIONS = (schemas: string) => `
select n.nspname as schema, p.proname as name,
  pg_get_function_identity_arguments(p.oid) as signature,
  l.lanname as language, p.provolatile as volatility,
  p.prosecdef as security_definer, coalesce(p.proconfig, '{}')::text[] as config,
  array(
    select r from unnest(array['anon', 'authenticated']) r
    where has_function_privilege(r, p.oid, 'EXECUTE')
  ) as execute
from pg_proc p
join pg_namespace n on n.oid = p.pronamespace
join pg_language l on l.oid = p.prolang
where p.oid in (
    select d.refobjid
    from pg_depend d
    join pg_policy pol on d.classid = 'pg_policy'::regclass and d.objid = pol.oid
    join pg_class c on c.oid = pol.polrelid
    join pg_namespace cn on cn.oid = c.relnamespace
    where d.refclassid = 'pg_proc'::regclass and cn.nspname = any(${schemas})
  )
  or (n.nspname = any(${schemas}) and ((p.prosecdef
    and p.prorettype not in ('trigger'::regtype, 'event_trigger'::regtype)) or exists (
    select 1 from unnest(p.proconfig) setting where setting not like 'search_path=%'
  )))
order by 1, 2, 3`;

// Every function of the read schemas that no extension owns, with its callers.
const FUNCTION_INVENTORY = (schemas: string) => `
select n.nspname as schema, p.proname as name,
  pg_get_function_identity_arguments(p.oid) as signature,
  array(
    select r.rolname::text from pg_roles r
    where r.rolname in ('anon', 'authenticated', 'service_role')
      and has_function_privilege(r.oid, p.oid, 'EXECUTE')
    order by array_position(array['anon', 'authenticated', 'service_role'], r.rolname::text)
  ) as execute,
  exists (
    select 1 from pg_depend d
    where d.classid = 'pg_policy'::regclass and d.refclassid = 'pg_proc'::regclass
      and d.refobjid = p.oid
  ) as policy,
  p.prorettype in ('trigger'::regtype, 'event_trigger'::regtype)
    or exists (select 1 from pg_trigger t where t.tgfoid = p.oid and not t.tgisinternal) as trigger
from pg_proc p
join pg_namespace n on n.oid = p.pronamespace
where n.nspname = any(${schemas}) and p.prokind in ('f', 'p')
  and not exists (
    select 1 from pg_depend e
    where e.classid = 'pg_proc'::regclass and e.objid = p.oid and e.deptype = 'e'
  )
order by 1, 2, 3`;

/** Reads the function inventory of `schemas` (`config functions`, BS643). */
async function getFunctionInventory(
  db: Queryable,
  schemas: readonly string[],
): Promise<InventoryFunction[]> {
  return (
    await rows<InventoryFunction>(db, FUNCTION_INVENTORY(literalArray(schemas)))
  ).map((row) => ({
    schema: row.schema,
    name: row.name,
    signature: row.signature,
    execute: row.execute,
    policy: row.policy,
    trigger: row.trigger,
  }));
}

/**
 * Roles the hook checks care about: the one Auth calls it as, and the API
 * roles.
 */
const HOOK_ROLES = literalArray([
  "supabase_auth_admin",
  "authenticated",
  "anon",
]);

// Auth hook functions by qualified name, with who may call them.
const HOOKS = (names: string) => `
select n.nspname as schema, p.proname as name,
  pg_get_function_identity_arguments(p.oid) as signature,
  l.lanname as language, p.provolatile as volatility,
  p.prosecdef as security_definer, coalesce(p.proconfig, '{}')::text[] as config,
  array(select r.rolname::text from pg_roles r
    where r.rolname = any(${HOOK_ROLES}) and has_function_privilege(r.oid, p.oid, 'execute')
    order by 1) as execute,
  exists(select 1 from aclexplode(coalesce(p.proacl, acldefault('f', p.proowner))) a
    where a.grantee = 0 and a.privilege_type = 'EXECUTE') as public_execute,
  array(select r.rolname::text from pg_roles r
    where r.rolname = any(${HOOK_ROLES}) and has_schema_privilege(r.oid, n.oid, 'usage')
    order by 1) as schema_usage,
  p.prosrc as source
from pg_proc p
join pg_namespace n on n.oid = p.pronamespace
join pg_language l on l.oid = p.prolang
where n.nspname || '.' || p.proname = any(${names})
order by 1, 2, 3`;

// The bodies of the functions behind `sessions` bootstrap entries, every overload,
// and with `shareable` those of every function in it a shared fill could call
// (BS430 only reads language sql, security invoker, non-volatile bodies).
const FUNCTION_SOURCES = (names: string, shareable: string | undefined) => `
select n.nspname as schema, p.proname as name, p.prosrc as source, 1 as function_source
from pg_proc p
join pg_namespace n on n.oid = p.pronamespace
join pg_language l on l.oid = p.prolang
where n.nspname || '.' || p.proname = any(${names})${
  shareable === undefined
    ? ""
    : `
  or (n.nspname = any(${shareable}) and l.lanname = 'sql'
    and not p.prosecdef and p.provolatile <> 'v')`
}
order by 1, 2, p.oid`;

const TRIGGERS = (schemas: string) => `
select t.tgrelid::int8 as table_id, t.tgname as name,
  pn.nspname || '.' || p.proname as function,
  case when t.tgtype & 2 = 2 then 'before' when t.tgtype & 64 = 64 then 'instead of' else 'after' end as timing,
  array_remove(array[
    case when t.tgtype & 4 = 4 then 'insert' end,
    case when t.tgtype & 16 = 16 then 'update' end,
    case when t.tgtype & 8 = 8 then 'delete' end,
    case when t.tgtype & 32 = 32 then 'truncate' end
  ], null)::text[] as events,
  case when t.tgtype & 1 = 1 then 'row' else 'statement' end as level,
  case when t.tgnargs > 0 then array(
    select replace(a, '\\\\', '\\') from unnest(string_to_array(left(encode(t.tgargs, 'escape'), -4), '\\000')) with ordinality as x(a, i) order by i
  ) end as args,
  case when pn.nspname || '.' || p.proname <> 'better_supabase.broadcast_topic'
    and p.prosrc ~ 'realtime\\.(broadcast_changes|send)\\s*\\(' then p.prosrc end as source,
  case when pn.nspname || '.' || p.proname <> 'better_supabase.broadcast_topic'
    and p.prosrc ~ 'realtime\\.(broadcast_changes|send)\\s*\\(' then obj_description(p.oid, 'pg_proc') end as comment,
  case when t.tgtype & 7 = 7 then p.prosrc end as body,
  l.lanname as language,
  t.tgenabled not in ('O', 'A') as disabled,
  obj_description(t.oid, 'pg_trigger') as trigger_comment,
  t.tgqual is not null as conditional,
  case when cardinality(t.tgattr::int2[]) > 0 then array(
    select a.attname from unnest(t.tgattr::int2[]) as k(attnum)
    join pg_attribute a on a.attrelid = t.tgrelid and a.attnum = k.attnum order by a.attname
  ) end::text[] as update_of
from pg_trigger t
join pg_class c on c.oid = t.tgrelid
join pg_namespace n on n.oid = c.relnamespace
join pg_proc p on p.oid = t.tgfoid
join pg_namespace pn on pn.oid = p.pronamespace
join pg_language l on l.oid = p.prolang
where not t.tgisinternal and n.nspname = any(${schemas})
order by 1, 2`;

// From the ACL rather than information_schema, which hides PUBLIC grants the
// introspecting role is not the grantor of. Grantee 0 is PUBLIC, which every
// role inherits. MAINTAIN (Postgres 17) stays out so snapshots match older
// servers.
const GRANTS = (schemas: string) => `
select c.oid::int8 as table_id, coalesce(r.rolname, 'PUBLIC') as role,
  array_agg(distinct acl.privilege_type order by acl.privilege_type)::text[] as privileges
from pg_class c
join pg_namespace n on n.oid = c.relnamespace
cross join lateral aclexplode(coalesce(c.relacl, acldefault('r', c.relowner))) acl
left join pg_roles r on r.oid = acl.grantee
where n.nspname = any(${schemas}) and c.relkind in ('r', 'p', 'v', 'm', 'f')
  and (acl.grantee = 0 or r.rolname in ('anon', 'authenticated', 'service_role'))
  and acl.privilege_type <> 'MAINTAIN'
group by 1, 2
order by 1, 2`;

const COLUMN_GRANTS = (schemas: string) => `
select c.oid::int8 as table_id, a.attname as column, coalesce(r.rolname, 'PUBLIC') as role,
  array_agg(distinct acl.privilege_type order by acl.privilege_type)::text[] as privileges
from pg_class c
join pg_namespace n on n.oid = c.relnamespace
join pg_attribute a on a.attrelid = c.oid and a.attnum > 0 and not a.attisdropped and a.attacl is not null
cross join lateral aclexplode(a.attacl) acl
left join pg_roles r on r.oid = acl.grantee
where n.nspname = any(${schemas})
  and (acl.grantee = 0 or r.rolname in ('anon', 'authenticated'))
  and acl.privilege_type in ('SELECT', 'INSERT', 'UPDATE')
group by 1, 2, 3
order by 1, 2, 3`;

const BUCKETS = `
select id, public, file_size_limit, allowed_mime_types,
  to_jsonb(b) ? 'versioning_status' as has_versioning,
  to_jsonb(b) -> 'versioning_status' as versioning_status,
  to_jsonb(b) ? 'lifecycle_configuration' as has_lifecycle,
  to_jsonb(b) -> 'lifecycle_configuration' as lifecycle_configuration
from storage.buckets b
order by id`;

const REALTIME = `
select schemaname || '.' || tablename as name
from pg_publication_tables
where pubname = 'supabase_realtime'
order by 1`;

// Settings for every database and for this one; the database's own win.
const ROLE_SETTINGS = `
select r.rolname as role, s.setconfig as config
from pg_catalog.pg_db_role_setting s
join pg_catalog.pg_roles r on r.oid = s.setrole
where r.rolname in ('authenticator', 'anon', 'authenticated')
  and s.setdatabase in (0, (select oid from pg_catalog.pg_database where datname = current_database()))
order by s.setdatabase`;

const FUNCTION_COMMENTS = (schemas: string) => `
select n.nspname || '.' || p.proname || '(' || pg_get_function_identity_arguments(p.oid) || ')' as key,
  obj_description(p.oid, 'pg_proc') as comment
from pg_proc p
join pg_namespace n on n.oid = p.pronamespace
where n.nspname = any(${schemas}) and obj_description(p.oid, 'pg_proc') is not null
order by 1`;

const VIEW_COLUMN_COMMENTS = (schemas: string) => `
select n.nspname || '.' || c.relname as view, a.attname as column,
  col_description(c.oid, a.attnum) as comment
from pg_class c
join pg_namespace n on n.oid = c.relnamespace
join pg_attribute a on a.attrelid = c.oid and a.attnum > 0 and not a.attisdropped
where n.nspname = any(${schemas}) and c.relkind in ('v', 'm')
  and col_description(c.oid, a.attnum) is not null
order by 1, 2`;

// Typegen resolves a domain to its base type but leaves out its NOT NULL and
// CHECK constraints, so record those of each domain reachable from the read
// schemas' functions and columns, traversing nested domains, arrays and
// composites and preserving inherited NOT NULL and CHECK constraints.
const FUNCTION_DOMAINS = (schemas: string) => `
with recursive roots(oid) as (
  select a.type_id
  from pg_proc p
  join pg_namespace n on n.oid = p.pronamespace
  cross join lateral unnest(array_append(coalesce(p.proallargtypes, p.proargtypes::oid[]), p.prorettype)) as a(type_id)
  where n.nspname = any(${schemas})
  union
  select a.atttypid
  from pg_attribute a
  join pg_class c on c.oid = a.attrelid
  join pg_namespace n on n.oid = c.relnamespace
  where n.nspname = any(${schemas})
    and a.attnum > 0 and not a.attisdropped
    and c.relkind in ('r', 'v', 'm', 'p', 'f')
),
reachable(oid) as (
  select oid from roots
  union
  select step.next_oid
  from reachable r
  join pg_type t on t.oid = r.oid
  cross join lateral (
    select t.typbasetype as next_oid where t.typbasetype <> 0
    union all
    select t.typelem as next_oid where t.typelem <> 0 and t.typcategory = 'A'
    union all
    select a.atttypid as next_oid
    from pg_attribute a
    where t.typtype = 'c' and t.typrelid <> 0
      and a.attrelid = t.typrelid and a.attnum > 0 and not a.attisdropped
  ) step
),
domain_chain(root_oid, oid, depth) as (
  select t.oid, t.oid, 0
  from pg_type t
  where t.typtype = 'd' and t.oid in (select oid from reachable)
  union all
  select dc.root_oid, parent.oid, dc.depth + 1
  from domain_chain dc
  join pg_type cur on cur.oid = dc.oid
  join pg_type parent on parent.oid = cur.typbasetype
  where parent.typtype = 'd'
)
select tn.nspname as schema, t.typname as name,
  bool_or(anc.typnotnull) as not_null,
  coalesce(
    array_agg(pg_get_constraintdef(c.oid) order by dc.depth desc, c.oid)
      filter (where c.oid is not null),
    '{}'
  ) as checks
from domain_chain dc
join pg_type t on t.oid = dc.root_oid
join pg_namespace tn on tn.oid = t.typnamespace
join pg_type anc on anc.oid = dc.oid
left join pg_constraint c on c.contypid = anc.oid and c.contype = 'c'
group by tn.nspname, t.typname
order by 1, 2`;

const HAS_TABLE = (qualified: string) =>
  `select to_regclass('${qualified}') is not null as present`;

const ACTIONS: Record<string, ForeignKeyAction> = {
  a: "no action",
  r: "restrict",
  c: "cascade",
  n: "set null",
  d: "set default",
};

interface ConstraintRow {
  table_id: number | string;
  name: string;
  type: "p" | "u" | "f" | "c";
  columns: string[];
  on_delete: string;
  on_update: string;
  deferrable: boolean;
  deferred: boolean;
  /** `s` simple, `f` full, `p` partial. */
  match_type: string;
  definition: string;
}

interface IndexRow {
  table_id: number | string;
  name: string;
  unique: boolean;
  primary: boolean;
  partial: boolean;
  method: string;
  predicate: string | null;
  keys: string[] | null;
  columns: string[];
}

interface PolicyRow {
  table_id: number | string;
  name: string;
  permissive: boolean;
  roles: string[];
  command: CatalogPolicy["command"];
  using_expr: string | null;
  check_expr: string | null;
  functions: string[] | null;
}

interface FunctionRow {
  schema: string;
  name: string;
  signature: string;
  language: string;
  volatility: "i" | "s" | "v";
  security_definer: boolean;
  config: string[] | null;
}

const VOLATILITY: Record<
  FunctionRow["volatility"],
  ExtrasFunction["volatility"]
> = { i: "immutable", s: "stable", v: "volatile" };

/** `['statement_timeout=5s']` as `{ statement_timeout: '5s' }`. */
function settingsOf(config: readonly string[] | null): Record<string, string> {
  const settings: Record<string, string> = {};

  for (const entry of config ?? []) {
    const at = entry.indexOf("=");

    if (at > 0) {
      settings[entry.slice(0, at)] = entry.slice(at + 1);
    }
  }

  return settings;
}

interface ExtrasFunctionRow extends FunctionRow {
  execute: string[];
}

interface HookRow extends FunctionRow {
  execute: string[];
  public_execute: boolean;
  schema_usage: string[];
  source: string | null;
}

/**
 * A hook function to introspect: `[auth.hook.<hook>]` pointing at
 * `schema.name`.
 */
export interface HookTarget {
  readonly hook: string;
  readonly schema: string;
  readonly name: string;
}

const functionOf = (row: FunctionRow): ExtrasFunction => ({
  schema: row.schema,
  name: row.name,
  signature: row.signature,
  language: row.language,
  volatility: VOLATILITY[row.volatility],
  securityDefiner: row.security_definer,
  settings: settingsOf(row.config),
});

/** The functions behind Auth hooks, in any schema, with their ACLs. */
async function getHooks(
  db: Queryable,
  targets: readonly HookTarget[],
): Promise<ExtrasHook[]> {
  if (targets.length === 0) {
    return [];
  }

  const found = await rows<HookRow>(
    db,
    HOOKS(literalArray(targets.map((t) => `${t.schema}.${t.name}`))),
  );

  return targets.map((target) => ({
    hook: target.hook,
    schema: target.schema,
    name: target.name,
    functions: found
      .filter((row) => row.schema === target.schema && row.name === target.name)
      .map((row): ExtrasHookFunction => ({
        ...functionOf(row),
        execute: row.execute,
        publicExecute: row.public_execute,
        schemaUsage: row.schema_usage,
        ...(row.source === null ? {} : { source: row.source }),
      })),
  }));
}

interface TriggerRow {
  table_id: number | string;
  name: string;
  function: string;
  timing: CatalogTrigger["timing"];
  events: CatalogTrigger["events"][number][];
  level: CatalogTrigger["level"];
  args: string[] | null;
  source: string | null;
  comment: string | null;
  /** The function body, only for row-level `before insert` triggers. */
  body: string | null;
  language: string;
  disabled: boolean;
  trigger_comment: string | null;
  conditional?: boolean;
  update_of?: string[] | null;
}

interface GrantRow {
  table_id: number | string;
  role: string;
  privileges: string[];
}

interface ColumnGrantRow extends GrantRow {
  column: string;
}

interface BucketRow {
  id: string;
  public: boolean;
  file_size_limit: number | string | null;
  allowed_mime_types: string[] | null;
  has_versioning: boolean;
  versioning_status: "DISABLED" | "ENABLED" | "SUSPENDED" | null;
  has_lifecycle: boolean;
  lifecycle_configuration: unknown;
}

async function rows<R>(db: Queryable, sql: string): Promise<R[]> {
  // SAFETY: each caller passes the row type that its SQL selects.
  return (await db.query(sql)).rows as R[];
}

/** Rows from a table owned by another Supabase service, if it exists. */
async function serviceRows<R>(
  db: Queryable,
  qualified: string,
  sql: string,
): Promise<R[]> {
  const [probe] = await rows<{ present: boolean }>(db, HAS_TABLE(qualified));

  return probe?.present ? rows<R>(db, sql) : [];
}

function groupById<T extends { table_id: number | string }>(
  list: readonly T[],
): Map<number, T[]> {
  const map = new Map<number, T[]>();

  for (const row of list) {
    const id = Number(row.table_id);
    const entry = map.get(id);

    if (entry) {
      entry.push(row);
    } else {
      map.set(id, [row]);
    }
  }

  return map;
}

/** Reads the extras for `schemas`, with the catalog queries in flight together. */
export async function getExtras(
  db: Queryable,
  schemas: readonly string[],
  hooks: readonly HookTarget[] = [],
  functionNames: readonly string[] = [],
  shareable = false,
): Promise<SnapshotExtras> {
  const list = literalArray(schemas);

  const [
    relations,
    constraintRows,
    indexRows,
    policyRows,
    triggerRows,
    grantRows,
    columnGrantRows,
    buckets,
    realtime,
    functions,
    roleRows,
    hookRows,
    commentRows,
    viewCommentRows,
    domainRows,
    sourceRows,
    inventory,
  ] = await Promise.all([
    rows<{
      id: number | string;
      schema: string;
      name: string;
      large: boolean;
      partition_of?: string | null;
    }>(db, RELATIONS(list)),
    rows<ConstraintRow>(db, CONSTRAINTS(list)),
    rows<IndexRow>(db, INDEXES(list)),
    rows<PolicyRow>(db, POLICIES(list)),
    rows<TriggerRow>(db, TRIGGERS(list)),
    rows<GrantRow>(db, GRANTS(list)),
    rows<ColumnGrantRow>(db, COLUMN_GRANTS(list)),
    serviceRows<BucketRow>(db, "storage.buckets", BUCKETS),
    rows<{ name: string }>(db, REALTIME),
    rows<ExtrasFunctionRow>(db, FUNCTIONS(list)),
    rows<{ role: string; config: string[] | null }>(db, ROLE_SETTINGS),
    hooks.length > 0 ? getHooks(db, hooks) : undefined,
    rows<{ key: string; comment: string }>(db, FUNCTION_COMMENTS(list)),
    rows<{ view: string; column: string; comment: string }>(
      db,
      VIEW_COLUMN_COMMENTS(list),
    ),
    rows<{
      schema: string;
      name: string;
      not_null: boolean;
      checks: string[] | null;
    }>(db, FUNCTION_DOMAINS(list)),
    functionNames.length > 0 || shareable
      ? rows<{ schema: string; name: string; source: string }>(
          db,
          FUNCTION_SOURCES(
            literalArray(functionNames),
            shareable ? list : undefined,
          ),
        )
      : [],
    getFunctionInventory(db, schemas),
  ]);

  const functionSources: Record<string, string> = {};

  for (const row of sourceRows) {
    const key = `${row.schema}.${row.name}`;
    functionSources[key] =
      key in functionSources
        ? `${functionSources[key]}\n${row.source}`
        : row.source;
  }

  const constraints = groupById(constraintRows);
  const indexes = groupById(indexRows);
  const policies = groupById(policyRows);
  const triggers = groupById(triggerRows);
  const grants = groupById(grantRows);
  const columnGrants = groupById(columnGrantRows);
  const roleSettings: Record<string, Record<string, string>> = {};

  for (const row of roleRows) {
    Object.assign((roleSettings[row.role] ??= {}), settingsOf(row.config));
  }

  const tables = relations.map((relation): ExtrasTable => {
    const id = Number(relation.id);
    const own = constraints.get(id) ?? [];
    const ownIndexes = indexes.get(id) ?? [];

    const uniques = own
      .filter((con) => con.type === "u")
      .map((con) => ({ name: con.name, columns: con.columns }));

    const constraintNames = new Set(own.map((con) => con.name));

    for (const index of ownIndexes) {
      if (
        index.unique &&
        !index.primary &&
        !index.partial &&
        !constraintNames.has(index.name)
      ) {
        uniques.push({ name: index.name, columns: index.columns });
      }
    }

    return {
      id,
      schema: relation.schema,
      name: relation.name,
      primaryKey: own.find((con) => con.type === "p")?.columns ?? [],
      uniques,
      foreignKeys: own
        .filter((con) => con.type === "f")
        .map((con) => ({
          name: con.name,
          onDelete: ACTIONS[con.on_delete] ?? "no action",
          onUpdate: ACTIONS[con.on_update] ?? "no action",
          ...(con.deferrable ? { deferrable: true as const } : {}),
          ...(con.deferrable && con.deferred
            ? { initiallyDeferred: true as const }
            : {}),
          ...matchOf(con.match_type),
        })),
      checks: own
        .filter((con) => con.type === "c")
        .map((con) => ({
          name: con.name,
          definition: con.definition,
          ...(con.columns.length > 0 ? { columns: con.columns } : {}),
        })),
      indexes: ownIndexes.map((index) => ({
        name: index.name,
        columns: index.columns,
        unique: index.unique,
        primary: index.primary,
        partial: index.partial,
        method: index.method,
        predicate: index.predicate,
        ...(index.keys ? { keys: index.keys } : {}),
      })),
      policies: (policies.get(id) ?? []).map((policy) => ({
        name: policy.name,
        command: policy.command,
        roles: policy.roles,
        permissive: policy.permissive,
        using: policy.using_expr,
        check: policy.check_expr,
        functions: policy.functions ?? [],
      })),
      triggers: (triggers.get(id) ?? []).map((trigger) => ({
        name: trigger.name,
        timing: trigger.timing,
        events: trigger.events,
        level: trigger.level,
        function: trigger.function,
        ...(trigger.args === null ? {} : { args: trigger.args }),
        ...(trigger.source === null ? {} : { source: trigger.source }),
        ...(trigger.comment === null ? {} : { comment: trigger.comment }),
        ...fillsOf(trigger),
        ...(trigger.disabled ? { disabled: true as const } : {}),
        ...(trigger.conditional ? { conditional: true as const } : {}),
        ...(trigger.update_of ? { updateOf: trigger.update_of } : {}),
        ...guardsOf(trigger.trigger_comment),
      })),
      grants: (grants.get(id) ?? []).map((grant) => ({
        role: grant.role,
        privileges: grant.privileges,
      })),
      columnGrants: (columnGrants.get(id) ?? []).map((grant) => ({
        column: grant.column,
        role: grant.role,
        privileges: grant.privileges,
      })),
      ...(relation.large ? { large: true as const } : {}),
      ...(relation.partition_of ? { partitionOf: relation.partition_of } : {}),
    };
  });

  return {
    tables,
    buckets: buckets.map((row): SnapshotBucket => ({
      id: row.id,
      public: row.public,
      fileSizeLimit:
        row.file_size_limit === null ? null : Number(row.file_size_limit),
      allowedMimeTypes: row.allowed_mime_types,
      ...(row.has_versioning ? { versioning: row.versioning_status } : {}),
      ...(row.has_lifecycle ? { lifecycle: row.lifecycle_configuration } : {}),
    })),
    realtime: realtime.map((row) => row.name),
    roleSettings,
    functions: functions.map((row) => ({
      ...functionOf(row),
      execute: row.execute,
    })),
    ...(hookRows ? { hooks: hookRows } : {}),
    ...(Object.keys(functionSources).length > 0 ? { functionSources } : {}),
    functionInventory: inventory,
    ...(commentRows.length > 0
      ? {
          functionComments: Object.fromEntries(
            commentRows.map((row) => [row.key, row.comment]),
          ),
        }
      : {}),
    ...(viewCommentRows.length > 0
      ? { viewColumnComments: viewColumnCommentsOf(viewCommentRows) }
      : {}),
    ...(domainRows.length > 0
      ? {
          domains: domainRows.map((row) => ({
            schema: row.schema,
            name: row.name,
            notNull: row.not_null,
            ...(row.checks && row.checks.length > 0
              ? { checks: row.checks }
              : {}),
          })),
        }
      : {}),
  };
}

function fillsOf(trigger: TriggerRow): { fills?: readonly string[] } {
  const fills =
    trigger.body === null
      ? undefined
      : triggerFills(trigger.language, trigger.body);

  return fills === undefined ? {} : { fills };
}

const GUARDS = /^\s*better-supabase:guards\(([^)]*)\)\s*$/gmu;

/**
 * The columns `better-supabase:guards(a, b)` names, on its own line of the
 * trigger's comment. A column may be double-quoted.
 */
function guardsOf(comment: string | null | undefined): {
  guards?: readonly string[];
} {
  const guards = [...(comment ?? "").matchAll(GUARDS)].flatMap((match) =>
    match[1]!
      .split(",")
      .map((column) =>
        column
          .trim()
          .replace(/^"(.*)"$/u, "$1")
          .replaceAll('""', '"'),
      )
      .filter((column) => column !== ""),
  );

  return guards.length === 0 ? {} : { guards };
}

/** `match full` and `match partial`; nothing for `match simple`. */
function matchOf(code: string): { match?: "full" | "partial" } {
  return code === "f"
    ? { match: "full" }
    : code === "p"
      ? { match: "partial" }
      : {};
}

function viewColumnCommentsOf(
  list: readonly { view: string; column: string; comment: string }[],
): Record<string, Record<string, string>> {
  const out: Record<string, Record<string, string>> = {};

  for (const row of list) {
    (out[row.view] ??= {})[row.column] = row.comment;
  }

  return out;
}
