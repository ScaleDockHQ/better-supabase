import type { RowScopesEvents } from "../../blocks/row-scopes/events.ts";
import type { ResolvedRowScope } from "../../core/row-scopes.ts";
import type {
  BlockSqlContext,
  BlockSqlContractFunction,
  BlockSqlEvents,
  BlockSqlNames,
} from "../context.ts";
import type { BlockSqlDefinition } from "../module-types.ts";
import type { RegisteredSubject } from "../subject-registry.ts";

import { resolveRowScopes } from "../../core/row-scopes.ts";
import { subjectTypeIdent } from "../../core/subject-type.ts";
import { sqlIdent, sqlString } from "../../core/template.ts";
import { createdOrUpdated } from "../event-verbs.ts";
import { policy as makePolicy, renderPolicy } from "../policy.ts";
import { recordGuard } from "../record-guard.ts";
import {
  fail,
  lockTable,
  schemaPreamble,
  triggerGrant,
  userGrant,
} from "../shared.ts";
import { registeredSubjects } from "../subject-registry.ts";
import { onSettings } from "../subjects.ts";
import { moduleOperations } from "./permissions-model.ts";

const PAYLOAD = [
  "organizationId",
  "rowScopeId",
  "userId",
  "kind",
  "valueId",
] as const;

const EVENTS: BlockSqlEvents<RowScopesEvents> = {
  "row_scope.created": { subject: "row-scopes", payload: [...PAYLOAD] },
  "row_scope.updated": { subject: "row-scopes", payload: [...PAYLOAD] },
  "row_scope.deleted": { subject: "row-scopes", payload: [...PAYLOAD] },
};

const NAMES: BlockSqlNames = {
  entities: {
    row_scope: { table: "scopes", singular: "row_scope", primary: true },
  },
  events: EVENTS,
  options: [],
  tables: {
    scopes: {
      name: "row_scopes",
      app: {},
      lifecycle: { tenant: "tenant", user: "user", export: true },
      columns: {
        id: "id",
        tenant: "tenant_id",
        user: "user_id",
        kind: "kind",
        value: "value_id",
        appliesTo: "applies_to",
        isDefault: "is_default",
        createdBy: "created_by",
        createdAt: "created_at",
      },
      optional: ["createdBy"],
    },
  },
};

/** A record type with its scopes. */
interface Binding {
  readonly subject: RegisteredSubject;
  readonly scopes: readonly ResolvedRowScope[];
}

function bindings(ctx: BlockSqlContext): readonly Binding[] {
  const registry = registeredSubjects(ctx.subjects, ctx.naming);

  const found = Object.entries(onSettings(ctx)).map(([type, settings]) => {
    const where = `blocks.row-scopes.on.${type}`;
    const subject = registry.find((item) => item.type === type);

    if (subject?.tenant === undefined) {
      throw new TypeError(
        `${where}: register "${type}" with a tenant column in config.recordTypes first`,
      );
    }

    return { subject, scopes: resolveRowScopes(where, settings) };
  });

  const relations = new Map<string, string>();

  for (const { subject, scopes } of found) {
    for (const scope of scopes) {
      if (scope.relation === "via") {
        const target = registry.find((item) => item.type === scope.via);

        if (target === undefined || target.type === subject.type) {
          throw new TypeError(
            `blocks.row-scopes.on.${subject.type}.scopes.${scope.kind}.via: "${scope.via ?? ""}" must be another record type in config.recordTypes`,
          );
        }

        continue;
      }

      const earlier = relations.get(scope.kind);

      if (earlier !== undefined && earlier !== scope.relation) {
        throw new TypeError(
          `blocks.row-scopes.on.${subject.type}.scopes.${scope.kind}: the kind is a ${earlier} scope on another record type; use one relation per kind`,
        );
      }

      relations.set(scope.kind, scope.relation);
    }
  }

  return found;
}

const NIL = "'00000000-0000-0000-0000-000000000000'::uuid";

function tables(ctx: BlockSqlContext): string {
  const t = ctx.table("scopes");
  const c = (column: string): string => ctx.col("scopes", column);

  const manage = ctx.permission(
    "manage",
    moduleOperations("row-scopes").manage,
  );

  const has = (column: string): boolean => ctx.has("scopes", column);

  const read = `${c("user")} = (select auth.uid()) or ${ctx.scope.check(c("tenant"), manage)}`;

  return `create table if not exists ${t} (
  ${c("id")} uuid primary key default gen_random_uuid(),
  ${c("tenant")} ${ctx.idType} not null,
  ${c("user")} uuid not null references auth.users (id) on delete cascade,
  ${c("kind")} text not null check (${c("kind")} ~ '^[a-z][a-z0-9_]{0,62}$'),
  ${c("value")} uuid,
  ${c("appliesTo")} text[],
  ${c("isDefault")} boolean not null default false check (not ${c("isDefault")} or ${c("value")} is not null),
${has("createdBy") ? `  ${c("createdBy")} uuid references auth.users (id) on delete set null,\n` : ""}  ${c("createdAt")} timestamptz not null default now()
);
create unique index if not exists ${ctx.naming.rename("row_scopes_unique_idx")} on ${t} (${c("tenant")}, ${c("user")}, ${c("kind")}, (coalesce(${c("value")}, ${NIL})));
create unique index if not exists ${ctx.naming.rename("row_scopes_default_idx")} on ${t} (${c("tenant")}, ${c("user")}, ${c("kind")}) where ${c("isDefault")};
create index if not exists ${ctx.naming.rename("row_scopes_user_idx")} on ${t} (${c("user")}, ${c("kind")});${has("createdBy") ? `\ncreate index if not exists ${ctx.naming.rename("row_scopes_created_by_idx")} on ${t} (${c("createdBy")}) where ${c("createdBy")} is not null;` : ""}
${lockTable(t, { read: true })}
${renderPolicy(makePolicy({ table: t, name: `${ctx.tableName("scopes").name}_read`, command: "select", roles: ["authenticated"], using: read }), { target: t })}
`;
}

/** What a caller's assignments restrict, read by the policies. */
function lookups(ctx: BlockSqlContext): string {
  const fn = (name: string): string => ctx.fn(name);
  const t = ctx.table("scopes");
  const c = (column: string): string => ctx.col("scopes", column);
  const mine = `x.${c("user")} = auth.uid() and (row_scope_tenants.subject_type is null or x.${c("appliesTo")} is null or row_scope_tenants.subject_type = any(x.${c("appliesTo")}))`;

  return `-- The tenants where the caller has an assignment of the kind (any kind when it
-- is null) that applies to the record type. Policies call these in a subquery,
-- so Postgres evaluates them once per statement.
create or replace function ${fn("row_scope_tenants")}(kind text, subject_type text)
returns setof ${ctx.idType}
language sql
stable
security definer
set search_path = ''
as $$
  select distinct x.${c("tenant")} from ${t} x
  where ${mine}
    and (row_scope_tenants.kind is null or x.${c("kind")} = row_scope_tenants.kind)
$$;
${userGrant(`${fn("row_scope_tenants")}(text, text)`)}

-- The values the caller is assigned for the kind, across tenants: ids are
-- unique, and a policy asks for the values only in a tenant the caller is
-- restricted in.
create or replace function ${fn("row_scope_values")}(kind text, subject_type text)
returns setof uuid
language sql
stable
security definer
set search_path = ''
as $$
  select x.${c("value")} from ${t} x
  where x.${c("user")} = auth.uid()
    and x.${c("kind")} = row_scope_values.kind
    and x.${c("value")} is not null
    and (row_scope_values.subject_type is null or x.${c("appliesTo")} is null or row_scope_values.subject_type = any(x.${c("appliesTo")}))
$$;
${userGrant(`${fn("row_scope_values")}(text, text)`)}

-- The caller's default value of the kind in a tenant, for a new record.
create or replace function ${fn("row_scope_default")}(kind text, subject_type text, tenant ${ctx.idType})
returns uuid
language sql
stable
security definer
set search_path = ''
as $$
  select x.${c("value")} from ${t} x
  where x.${c("user")} = auth.uid()
    and x.${c("tenant")} = row_scope_default.tenant
    and x.${c("kind")} = row_scope_default.kind
    and x.${c("isDefault")}
    and (x.${c("appliesTo")} is null or row_scope_default.subject_type = any(x.${c("appliesTo")}))
$$;
${userGrant(`${fn("row_scope_default")}(text, text, ${ctx.idType})`)}
`;
}

function scopeCheck(
  ctx: BlockSqlContext,
  binding: Binding,
  scope: ResolvedRowScope,
  registry: readonly RegisteredSubject[],
): string {
  const { subject } = binding;
  const s = ctx.schema;
  const column = sqlIdent(scope.column);
  const tenant = subject.tenant ?? "";
  const type = sqlString(subject.type);

  const restricted = (kind: string): string =>
    `${tenant} = any(array(select ${s}.row_scope_tenants(${kind}, ${type})))`;

  const empty = scope.nullVisible ? `${column} is null or ` : "";

  switch (scope.relation) {
    case "link": {
      return `(not (${restricted(sqlString(scope.kind))}) or ${empty}${column} = any(array(select ${s}.row_scope_values(${sqlString(scope.kind)}, ${type}))))`;
    }

    case "owner": {
      return `(not (${restricted(sqlString(scope.kind))}) or ${empty}${column} = (select auth.uid()))`;
    }

    case "via": {
      const target = registry.find((item) => item.type === scope.via);

      if (target === undefined) {
        throw new TypeError(
          `row-scopes: unknown record type ${scope.via ?? ""}`,
        );
      }

      return `(not (${restricted("null::text")}) or ${empty}exists (select 1 from ${target.qualified} v where v.${target.id} = ${subject.qualified}.${column}))`;
    }

    default: {
      const never: never = scope.relation;

      throw new TypeError(`Unknown row scope relation "${String(never)}"`);
    }
  }
}

function restriction(
  ctx: BlockSqlContext,
  binding: Binding,
  registry: readonly RegisteredSubject[],
): string {
  const { subject, scopes } = binding;

  const check = scopes
    .map((scope) => scopeCheck(ctx, binding, scope, registry))
    .join("\n  and ");

  const policy = renderPolicy(
    makePolicy({
      table: subject.qualified,
      name: "bsb_row_scopes",
      roles: ["authenticated"],
      permissive: false,
      using: check,
      check,
    }),
    { target: subject.qualified },
  );

  const defaults = scopes.filter((scope) => scope.relation === "link");

  if (defaults.length === 0) {
    return policy;
  }

  const ident = subjectTypeIdent(subject.type);
  const fn = ctx.fn(`row_scopes_default_${ident}`);
  const trigger = ctx.trigger(`row_scopes_default_${ident}`);

  const sets = defaults
    .map((scope) => {
      const column = sqlIdent(scope.column);

      return `  if new.${column} is null then
    new.${column} := ${ctx.schema}.row_scope_default(${sqlString(scope.kind)}, ${sqlString(subject.type)}, new.${subject.tenant ?? ""});
  end if;`;
    })
    .join("\n");

  return `${policy}
-- A new ${subject.type} without a value takes the caller's default.
create or replace function ${fn}()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
${sets}
  return new;
end;
$$;
${triggerGrant(`${fn}()`)}
drop trigger if exists ${trigger} on ${subject.qualified};
create trigger ${trigger} before insert on ${subject.qualified}
  for each row execute function ${fn}();`;
}

function functions(ctx: BlockSqlContext, all: readonly Binding[]): string {
  const fn = (name: string): string => ctx.fn(name);
  const t = ctx.table("scopes");
  const c = (column: string): string => ctx.col("scopes", column);

  const manage = ctx.permission(
    "manage",
    moduleOperations("row-scopes").manage,
  );

  const has = (column: string): boolean => ctx.has("scopes", column);

  const kinds = new Map<string, { relation: string; types: Set<string> }>();

  for (const { subject, scopes } of all) {
    for (const scope of scopes) {
      if (scope.relation === "via") {
        continue;
      }

      const entry = kinds.get(scope.kind) ?? {
        relation: scope.relation,
        types: new Set<string>(),
      };

      entry.types.add(subject.type);
      kinds.set(scope.kind, entry);
    }
  }

  const kindList = [...kinds.keys()].map((kind) => sqlString(kind));

  // `x not in (null)` is null, not true, so with no kinds every kind is unknown.
  const knownKind = (param: string): string =>
    kindList.length === 0 ? "false" : `${param} in (${kindList.join(", ")})`;

  const ownerKinds = [...kinds.entries()]
    .filter(([, entry]) => entry.relation === "owner")
    .map(([kind]) => sqlString(kind));

  const ownerList =
    ownerKinds.length === 0 ? "(null)" : `(${ownerKinds.join(", ")})`;

  const typeList = all.map(({ subject }) => sqlString(subject.type));

  const json = (row: string): string =>
    `jsonb_build_object('id', ${row}.${c("id")}, 'organizationId', ${row}.${c("tenant")}, 'userId', ${row}.${c("user")}, 'kind', ${row}.${c("kind")}, 'valueId', ${row}.${c("value")}, 'appliesTo', to_jsonb(${row}.${c("appliesTo")}), 'isDefault', ${row}.${c("isDefault")}, 'createdBy', ${has("createdBy") ? `${row}.${c("createdBy")}` : "null"}, 'createdAt', ${row}.${c("createdAt")})`;

  const record = (event: string, row: string): string =>
    ctx.record({
      type: event,
      payload: `jsonb_build_object('organizationId', ${row}.${c("tenant")}, 'rowScopeId', ${row}.${c("id")}, 'userId', ${row}.${c("user")}, 'kind', ${row}.${c("kind")}, 'valueId', ${row}.${c("value")})`,
      subject: `'row-scopes/' || ${row}.${c("id")}::text`,
      tenant: `${row}.${c("tenant")}::text`,
      audit: {
        category: "access",
        targetType: "row_scope",
        recordId: `${row}.${c("id")}::text`,
        targetLabel: `${row}.${c("kind")}`,
      },
    });

  const declared = all.flatMap(({ subject, scopes }) =>
    scopes.map(
      (scope) =>
        `jsonb_build_object('subjectType', ${sqlString(subject.type)}, 'kind', ${sqlString(scope.kind)}, 'relation', ${sqlString(scope.relation)}, 'column', ${sqlString(scope.column)}, 'nullVisible', ${String(scope.nullVisible)}, 'via', ${scope.via === undefined ? "null" : sqlString(scope.via)})`,
    ),
  );

  return `-- Gives a user a scope in a tenant: kind is a scope of config, value the id
-- the user is limited to (none for an owner scope), applies_to the record types
-- it limits (all of the kind's types when null). is_default makes the value the
-- user's default on new records of the kind. Assigning the same value again
-- changes applies_to and is_default. Needs row_scopes.manage.
create or replace function ${fn("assign_row_scope")}(tenant ${ctx.idType}, target_user uuid, kind text, value_id uuid default null, applies_to text[] default null, is_default boolean default false)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_old ${t};
  v_row ${t};
  v_types text[];
begin
  if not ${ctx.scope.can("assign_row_scope.tenant", manage)} then
    ${fail("ROW_SCOPE_FORBIDDEN", `You need ${manage.replaceAll("'", "")} to assign a row scope`)}
  end if;
  if assign_row_scope.kind is null or not ${knownKind("assign_row_scope.kind")} then
    ${fail("ROW_SCOPE_KIND_UNKNOWN", "kind must be a scope kind declared in blocks.row-scopes.on", "22023")}
  end if;
  if assign_row_scope.kind in ${ownerList} then
    if assign_row_scope.value_id is not null or assign_row_scope.is_default then
      ${fail("ROW_SCOPE_INVALID", "An owner scope has no value and no default", "22023")}
    end if;
  elsif assign_row_scope.value_id is null then
    ${fail("ROW_SCOPE_INVALID", "A link scope needs the value the user is limited to", "22023")}
  end if;
  v_types := array[${typeList.join(", ")}]::text[];
  if assign_row_scope.applies_to is not null and (
    cardinality(assign_row_scope.applies_to) = 0
    or not assign_row_scope.applies_to <@ v_types
  ) then
    ${fail("ROW_SCOPE_INVALID", "applies_to must list record types of blocks.row-scopes.on", "22023")}
  end if;
  if not exists (select 1 from auth.users u where u.id = assign_row_scope.target_user) then
    ${fail("ROW_SCOPE_USER_NOT_FOUND", "No user has this id", "P0002")}
  end if;
  select * into v_old from ${t} x
  where x.${c("tenant")} = assign_row_scope.tenant
    and x.${c("user")} = assign_row_scope.target_user
    and x.${c("kind")} = assign_row_scope.kind
    and coalesce(x.${c("value")}, ${NIL}) = coalesce(assign_row_scope.value_id, ${NIL})
  for update;
  if assign_row_scope.is_default then
    update ${t} x set ${c("isDefault")} = false
    where x.${c("tenant")} = assign_row_scope.tenant
      and x.${c("user")} = assign_row_scope.target_user
      and x.${c("kind")} = assign_row_scope.kind
      and x.${c("isDefault")}
      and x.${c("id")} is distinct from v_old.${c("id")};
  end if;
  if v_old.${c("id")} is null then
    insert into ${t} (${c("tenant")}, ${c("user")}, ${c("kind")}, ${c("value")}, ${c("appliesTo")}, ${c("isDefault")}${has("createdBy") ? `, ${c("createdBy")}` : ""})
    values (assign_row_scope.tenant, assign_row_scope.target_user, assign_row_scope.kind, assign_row_scope.value_id, assign_row_scope.applies_to, assign_row_scope.is_default${has("createdBy") ? ", auth.uid()" : ""})
    returning * into v_row;
  else
    update ${t} x set
      ${c("appliesTo")} = assign_row_scope.applies_to,
      ${c("isDefault")} = assign_row_scope.is_default
    where x.${c("id")} = v_old.${c("id")}
    returning * into v_row;
  end if;
  ${createdOrUpdated(`v_old.${c("id")} is null`, (verb) => record(`row_scope.${verb}`, "v_row"))}
  return ${json("v_row")};
end;
$$;
${userGrant(`${fn("assign_row_scope")}(${ctx.idType}, uuid, text, uuid, text[], boolean)`)}

-- Takes an assignment away. Needs row_scopes.manage in its tenant.
create or replace function ${fn("revoke_row_scope")}(scope uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row ${t};
begin
  select * into v_row from ${t} x where x.${c("id")} = revoke_row_scope.scope;
  if v_row.${c("id")} is null then
    return false;
  end if;
  ${recordGuard({
    scope: ctx.scope,
    tenant: `v_row.${c("tenant")}`,
    // The read policy: the assigned user, or a manager of the tenant.
    read: {
      test: (tenant) =>
        `(v_row.${c("user")} = (select auth.uid()) or ${ctx.scope.can(tenant, manage)})`,
    },
    write: manage,
    missing: "return false;",
    forbidden: fail(
      "ROW_SCOPE_FORBIDDEN",
      `You need ${manage.replaceAll("'", "")} to revoke a row scope`,
    ),
    service: "false",
  })}
  delete from ${t} x where x.${c("id")} = v_row.${c("id")};
  ${record("row_scope.deleted", "v_row")}
  return true;
end;
$$;
${userGrant(`${fn("revoke_row_scope")}(uuid)`)}

-- The assignments of a user in a tenant: the caller's own (target_user null),
-- or anyone's with row_scopes.manage.
create or replace function ${fn("list_row_scopes")}(tenant ${ctx.idType}, target_user uuid default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_user uuid := coalesce(list_row_scopes.target_user, auth.uid());
begin
  if v_user is distinct from auth.uid()
    and not ${ctx.scope.can("list_row_scopes.tenant", manage)} then
    ${fail("ROW_SCOPE_FORBIDDEN", `You need ${manage.replaceAll("'", "")} to read another user's row scopes`)}
  end if;
  return coalesce((
    select jsonb_agg(${json("x")} order by x.${c("kind")}, x.${c("createdAt")}, x.${c("id")})
    from ${t} x
    where x.${c("tenant")} = list_row_scopes.tenant and x.${c("user")} = v_user
  ), '[]'::jsonb);
end;
$$;
${userGrant(`${fn("list_row_scopes")}(${ctx.idType}, uuid)`)}

-- The declared scopes: record type, kind, relation and column.
create or replace function ${fn("row_scope_kinds")}()
returns jsonb
language sql
stable
set search_path = ''
as $$
  select ${declared.length === 0 ? "'[]'::jsonb" : `jsonb_build_array(\n    ${declared.join(",\n    ")}\n  )`}
$$;
${userGrant(`${fn("row_scope_kinds")}()`)}
`;
}

function build(ctx: BlockSqlContext): string {
  const all = bindings(ctx);
  const registry = registeredSubjects(ctx.subjects, ctx.naming);

  return `${schemaPreamble(ctx)}
-- Row scopes: a user's assignments of a link value (a branch, a legal entity)
-- or of their own records narrow the rows they see inside a tenant, through a
-- restrictive policy on each scoped record type.
${tables(ctx)}${lookups(ctx)}${functions(ctx, all)}
${all.map((binding) => restriction(ctx, binding, registry)).join("\n\n")}
`;
}

function contract(): readonly BlockSqlContractFunction[] {
  return [
    {
      name: "assign_row_scope",
      args: ["{id}", "uuid", "text", "uuid", "text[]", "boolean"],
      returns: "jsonb",
    },
    { name: "revoke_row_scope", args: ["uuid"], returns: "boolean" },
    { name: "list_row_scopes", args: ["{id}", "uuid"], returns: "jsonb" },
    { name: "row_scope_kinds", args: [], returns: "jsonb" },
  ];
}

export const ROW_SCOPES: BlockSqlDefinition = {
  name: "row-scopes",
  scopes: ["tenant"],
  title: "Row scopes",
  description:
    "Limits what a user sees inside a tenant by a link value (a branch, a legal entity), by ownership or through a linked record, with a restrictive policy on each scoped record type.",
  requires: ["memberships", "permissions", "subjects"],
  integrates: ["outbox", "audit", "data-lifecycle"],
  target: "schema",
  modes: ["managed"],
  version: 1,
  internal: ["row_scope_tenants", "row_scope_values", "row_scope_default"],
  names: NAMES,
  contract,
  build,
};
