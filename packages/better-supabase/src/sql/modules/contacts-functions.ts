import type { BlockSqlContext } from "../context.ts";
import type { BlockSqlScope } from "../scope.ts";

import { sqlString } from "../../core/template.ts";
import {
  filterAny,
  filterSet,
  listBody,
  listDeclare,
  searchPattern,
} from "../list-template.ts";
import { requireTouched } from "../record-guard.ts";
import {
  columnsObject,
  fail,
  pageSize,
  SERVICE_CALLER,
  userGrant,
} from "../shared.ts";
import { recordMergeFunction } from "../subject-merge-sql.ts";
import { watchSql } from "../watch-sql.ts";
import { partyGuard } from "./contacts-guard.ts";
import { identityMergeMoves } from "./contacts-identities.ts";
import { personMergeMoves } from "./contacts-inbox.ts";
import { roleJson, termsChecks } from "./contacts-roles.ts";
import { asText } from "./over-app.ts";

export interface PartyNames {
  /** The block's scope checks. */
  readonly scope: BlockSqlScope;
  readonly fn: (name: string) => string;
  readonly t: (table: string) => string;
  readonly c: (table: string, column: string) => string;
  readonly read: string;
  readonly write: string;
  readonly manage: string;
  /** The `text[]` of company lifecycle stages; the first is the default. */
  readonly companyStages: string;
  /** The `text[]` of person lifecycle stages; the first is the default. */
  readonly personStages: string;
  /** The `text[]` of roles a company or person can have (`options.roles`). */
  readonly roles: string;
  readonly approveSupplier: string;
}

export type Kind = "company" | "person";

/**
 * ` || jsonb_build_object('fields', ...)` with a company's extra columns (the
 * columns your schema files add) for row `alias`; empty for people and without
 * extra columns.
 */
function extraFields(ctx: BlockSqlContext, kind: Kind, alias: string): string {
  if (kind !== "company") {
    return "";
  }

  const extras = ctx.extraColumns("companies");

  return extras.length === 0
    ? ""
    : ` || jsonb_build_object('fields', ${columnsObject(
        alias,
        extras.map((extra) => extra.name),
      )})`;
}

/**
 * A company or person row `alias` as jsonb: its columns, a company's extra
 * columns under `fields`, and the role columns under fixed keys.
 */
export function partyJson(
  ctx: BlockSqlContext,
  kind: Kind,
  alias: string,
): string {
  return `to_jsonb(${alias})${extraFields(ctx, kind, alias)}${roleJson(ctx, SPEC[kind].table, alias)}`;
}

interface Field {
  /** The attrs key, camelCase. */
  readonly key: string;
  /** The logical column. */
  readonly column: string;
  /** SQL over `v` (the attrs value as text) that the column stores. */
  readonly value: (v: string) => string;
}

const text = (v: string): string => `nullif(trim(${v}), '')`;
const lower = (v: string): string => `lower(nullif(trim(${v}), ''))`;
const uuid = (v: string): string => `nullif(${v}, '')::uuid`;
const bigint = (v: string): string => `nullif(trim(${v}), '')::bigint`;
const upper = (v: string): string => `upper(nullif(trim(${v}), ''))`;

/** A phone number in E.164 form; a check refuses what still isn't. */
const phone = (v: string): string =>
  `nullif(better_supabase.normalize_phone(nullif(trim(${v}), '')), '')`;

/** The commercial terms companies and people share. */
const TERMS: readonly Field[] = [
  { key: "customerTermsId", column: "customerTermsId", value: uuid },
  { key: "supplierTermsId", column: "supplierTermsId", value: uuid },
  { key: "creditLimit", column: "creditLimit", value: bigint },
  { key: "creditCurrency", column: "creditCurrency", value: upper },
  { key: "creditBlock", column: "creditBlock", value: lower },
  { key: "language", column: "language", value: text },
];

const FIELDS: Readonly<Record<Kind, readonly Field[]>> = {
  company: [
    { key: "name", column: "name", value: text },
    { key: "domain", column: "domain", value: lower },
    { key: "website", column: "website", value: text },
    { key: "vatId", column: "vatId", value: text },
    { key: "legalName", column: "legalName", value: text },
    { key: "registrationId", column: "registrationId", value: text },
    { key: "phone", column: "phone", value: phone },
    { key: "lifecycle", column: "lifecycle", value: text },
    { key: "ownerId", column: "owner", value: uuid },
    ...TERMS,
  ],
  person: [
    { key: "name", column: "name", value: text },
    { key: "email", column: "email", value: lower },
    { key: "phone", column: "phone", value: phone },
    { key: "title", column: "title", value: text },
    { key: "mode", column: "mode", value: lower },
    { key: "lifecycle", column: "lifecycle", value: text },
    { key: "ownerId", column: "owner", value: uuid },
    { key: "userId", column: "user", value: uuid },
    ...TERMS,
  ],
};

const SPEC = {
  company: {
    table: "companies",
    fn: "upsert_company",
    hook: "company",
    subject: "companies",
    idKey: "companyId",
    taken: ["PARTY_DOMAIN_TAKEN", "another company has this domain"],
  },
  person: {
    table: "people",
    fn: "upsert_person",
    hook: "person",
    subject: "persons",
    idKey: "personId",
    taken: ["PARTY_EMAIL_TAKEN", "another person has this email"],
  },
} as const;

/** The fields of `kind` whose column the table has. */
const fieldsOf = (ctx: BlockSqlContext, kind: Kind): readonly Field[] =>
  FIELDS[kind].filter((field) => ctx.has(SPEC[kind].table, field.column));

/** PL/pgSQL that refuses attrs keys of `kind` whose column the app maps to null. */
function unsupported(ctx: BlockSqlContext, kind: Kind, attrs: string): string {
  const { table } = SPEC[kind];

  return [
    ...FIELDS[kind].map((field) => [field.key, field.column] as const),
    ...(kind === "company" ? [["address", "address"] as const] : []),
  ]
    .filter(([, column]) => !ctx.has(table, column))
    .map(
      ([key, column]) => `
  if ${attrs} ->> ${sqlString(key)} is not null then
    ${fail("PARTY_FIELD_UNSUPPORTED", `this ${ctx.tableName(table).name} table has no ${column} column`, "22023")}
  end if;`,
    )
    .join("");
}

/**
 * PL/pgSQL that refuses a person mode other than `external` (outside the
 * organization) or `tenant` (a member, so a user is needed).
 */
function modeCheck(ctx: BlockSqlContext, kind: Kind, attrs: string): string {
  if (kind !== "person" || !ctx.has("people", "mode")) {
    return "";
  }

  return `
  if ${attrs} ? 'mode' and coalesce(lower(trim(${attrs} ->> 'mode')), '') not in ('external', 'tenant') then
    ${fail("PARTY_MODE_INVALID", "a person is external or tenant", "22023")}
  end if;
  if v_created and lower(trim(${attrs} ->> 'mode')) = 'tenant' and nullif(${attrs} ->> 'userId', '') is null then
    ${fail("PARTY_MODE_INVALID", "a tenant person needs a userId", "22023")}
  end if;`;
}

const guard = (
  scope: BlockSqlScope,
  tenant: string,
  permission: string,
  code: string,
): string =>
  `if not (${SERVICE_CALLER} or ${scope.can(tenant, permission)}) then
    ${fail(code, "not allowed to change companies and people")}
  end if;`;

function saveFunction(
  ctx: BlockSqlContext,
  names: PartyNames,
  kind: Kind,
): string {
  const spec = SPEC[kind];
  const { t, c } = names;
  const col = (logical: string): string => c(spec.table, logical);
  const fnName = spec.fn;
  const arg = (key: string): string => `${fnName}.attrs ->> ${sqlString(key)}`;
  const has = (key: string): string => `${fnName}.attrs ? ${sqlString(key)}`;
  const fields = fieldsOf(ctx, kind);
  const exists = (logical: string): boolean => ctx.has(spec.table, logical);
  const address = kind === "company" && exists("address");
  const owner = exists("owner");
  const stages = kind === "company" ? names.companyStages : names.personStages;
  // the columns your schema files add adds columns to companies; people take custom fields.
  const extras = kind === "company" ? ctx.extraColumns("companies") : [];
  const table = t(spec.table);

  const extraValue = (ident: string): string =>
    `(jsonb_populate_record(null::${table}, ${fnName}.attrs)).${ident}`;

  // The lifecycle column can be the app's enum.
  const lifecycle = (value: string): string =>
    ctx.cast(spec.table, "lifecycle", value);

  const insertColumns = [
    col("tenant"),
    ...fields.map((field) => col(field.column)),
    ...(address ? [col("address")] : []),
    ...(exists("createdBy") ? [col("createdBy")] : []),
    ...extras.map((extra) => extra.ident),
  ];

  const insertValues = [
    `${fnName}.tenant`,
    ...fields.map((field) => {
      if (field.key === "lifecycle") {
        return lifecycle(
          `coalesce(${field.value(arg(field.key))}, (${stages})[1])`,
        );
      }

      return field.key === "mode"
        ? `coalesce(${field.value(arg(field.key))}, 'external')`
        : field.value(arg(field.key));
    }),
    ...(address ? [`${fnName}.attrs -> 'address'`] : []),
    ...(exists("createdBy") ? ["auth.uid()"] : []),
    ...extras.map((extra) => extraValue(extra.ident)),
  ];

  const updates = [
    ...fields.map(
      (field) =>
        `${col(field.column)} = case when ${has(field.key)} then ${field.key === "name" || field.key === "lifecycle" || field.key === "mode" ? `coalesce(${field.key === "lifecycle" ? lifecycle(field.value(arg(field.key))) : field.value(arg(field.key))}, x.${col(field.column)})` : field.value(arg(field.key))} else x.${col(field.column)} end`,
    ),
    ...(address
      ? [
          `${col("address")} = case when ${has("address")} then ${fnName}.attrs -> 'address' else x.${col("address")} end`,
        ]
      : []),
    ...extras.map(
      (extra) =>
        `${extra.ident} = case when ${has(extra.name)} then ${extraValue(extra.ident)} else x.${extra.ident} end`,
    ),
    `${col("updatedAt")} = now()`,
  ];

  const payload = `jsonb_build_object('organizationId', ${fnName}.tenant, ${sqlString(spec.idKey)}, v_id, 'name', v_row ->> ${sqlString(ctx.colName(spec.table, "name"))})`;
  const subject = `'${spec.subject}/' || v_id::text`;

  const watch = watchSql(ctx, {
    tenant: `${fnName}.tenant`,
    user: "v_owner",
    subjectType: sqlString(kind),
    subjectId: "v_id::text",
  });

  return `
-- Creates a ${kind} (${kind} null) or updates the keys attrs names.
-- Returns its row. The owner watches it when notifications is installed.
create or replace function ${names.fn(fnName)}(tenant ${ctx.idType}, ${kind} uuid, attrs jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_id uuid := ${fnName}.${kind};
  v_created boolean := ${fnName}.${kind} is null;
  v_row jsonb;
  v_owner uuid;
  v_previous_owner uuid;
begin
  ${guard(names.scope, `${fnName}.tenant`, names.write, "PARTY_FORBIDDEN")}
  if jsonb_typeof(coalesce(${fnName}.attrs, '{}')) <> 'object' then
    ${fail("PARTY_ATTRS_INVALID", "attrs must be an object", "22023")}
  end if;${unsupported(ctx, kind, `${fnName}.attrs`)}
  if ${has("lifecycle")} and not (${arg("lifecycle")} = any (${stages})) then
    ${fail("PARTY_LIFECYCLE_INVALID", "unknown lifecycle stage", "22023")}
  end if;${modeCheck(ctx, kind, `${fnName}.attrs`)}${termsChecks(ctx, spec.table, `${fnName}.attrs`, `${fnName}.tenant`)}
  ${ctx.hook(`before_${spec.hook}_save`, [
    [ctx.idType, `${fnName}.tenant`],
    ["uuid", `${fnName}.${kind}`],
    ["jsonb", `${fnName}.attrs`],
  ])}
  begin
    if v_created then
      if ${text(arg("name"))} is null then
        ${fail("PARTY_NAME_REQUIRED", "a name is required", "23502")}
      end if;
      insert into ${table} (${insertColumns.join(", ")})
      values (${insertValues.join(", ")})
      returning ${owner ? `${col("id")}, ${col("owner")} into v_id, v_owner` : `${col("id")} into v_id`};
    else${
      owner
        ? `
      select x.${col("owner")} into v_previous_owner from ${table} x
      where x.${col("id")} = ${fnName}.${kind} and x.${col("tenant")} = ${fnName}.tenant;`
        : ""
    }
      ${requireTouched(
        `update ${table} x set ${updates.join(",\n        ")}
      where x.${col("id")} = ${fnName}.${kind} and x.${col("tenant")} = ${fnName}.tenant and x.${col("mergedInto")} is null
      returning x.${owner ? col("owner") : col("id")} into ${owner ? "v_owner" : "v_id"};`,
        fail("PARTY_NOT_FOUND", `${kind} not found`, "P0002"),
        6,
      )}
    end if;
  exception when unique_violation then
    ${fail(spec.taken[0], spec.taken[1], "23505")}
  end;
  select ${partyJson(ctx, kind, "x")} into v_row from ${table} x where x.${col("id")} = v_id;
  if v_created then
    ${ctx.record({ type: `${kind}.created`, payload, subject, tenant: `${fnName}.tenant::text`, audit: false })}
  else
    ${ctx.record({ type: `${kind}.updated`, payload, subject, tenant: `${fnName}.tenant::text`, audit: false })}
  end if;${
    watch === ""
      ? ""
      : `
  if v_owner is not null and v_owner is distinct from v_previous_owner then
    ${watch}
  end if;`
  }
  ${ctx.hook(`after_${spec.hook}_save`, [
    ["uuid", "v_id"],
    ["boolean", "v_created"],
  ])}
  return v_row;
end;
$$;
${userGrant(`${names.fn(fnName)}(${ctx.idType}, uuid, jsonb)`)}
`;
}

function archiveFunction(
  ctx: BlockSqlContext,
  names: PartyNames,
  kind: Kind,
): string {
  const spec = SPEC[kind];
  const { t, c, fn } = names;
  const col = (logical: string): string => c(spec.table, logical);
  const name = `archive_${kind}`;

  return `
-- Archives a ${kind} (archived true) or restores it.
create or replace function ${fn(name)}(id uuid, archived boolean)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tenant ${ctx.idType};
  v_name text;
  v_was timestamptz;
begin
  select x.${col("tenant")}, x.${col("name")}, x.${col("archivedAt")} into v_tenant, v_name, v_was from ${t(spec.table)} x where x.${col("id")} = ${name}.id;
  if v_tenant is null then
    return false;
  end if;
  ${partyGuard(names, "v_tenant", "return false;", names.write)}
  begin
    update ${t(spec.table)} x set ${col("archivedAt")} = case when ${name}.archived then coalesce(x.${col("archivedAt")}, now()) end, ${col("updatedAt")} = now()
    where x.${col("id")} = ${name}.id;
  exception when unique_violation then
    ${fail(spec.taken[0], spec.taken[1], "23505")}
  end;
  if ${name}.archived then
    __RECORD__
  elsif v_was is not null then
    __RESTORED__
  end if;
  return true;
end;
$$;
${userGrant(`${fn(name)}(uuid, boolean)`)}
`;
}

function mergeFunction(
  ctx: BlockSqlContext,
  names: PartyNames,
  kind: Kind,
): string {
  const spec = SPEC[kind];
  const { t, c } = names;
  const col = (logical: string): string => c(spec.table, logical);
  const li = (logical: string): string => c("links", logical);
  const linkColumn = kind === "company" ? li("company") : li("person");
  const role = ctx.has("links", "role");

  return recordMergeFunction(ctx, {
    name: kind === "company" ? "merge_companies" : "merge_people",
    table: spec.table,
    guard: (tenant) =>
      guard(names.scope, tenant, names.manage, "PARTY_FORBIDDEN"),
    hidden: (tenant, missing) => partyGuard(names, tenant, missing, names.read),
    notFound: ["PARTY_NOT_FOUND", `${kind} not found`],
    invalid: [
      "PARTY_MERGE_INVALID",
      "merge two different, unmerged records of one organization",
    ],
    clear: [kind === "company" ? "domain" : "email"],
    fill: [
      ...fieldsOf(ctx, kind)
        .filter(
          (field) =>
            field.key !== "name" &&
            field.key !== "lifecycle" &&
            field.key !== "mode",
        )
        .map((field) => field.column),
      ...(ctx.has(spec.table, "supplierStatus") ? ["supplierStatus"] : []),
    ],
    move: (
      keep,
      drop,
    ) => `insert into ${t("links")} (${li("tenant")}, ${li("company")}, ${li("person")}${role ? `, ${li("role")}` : ""}, ${li("isPrimary")})
  select l.${li("tenant")}, ${kind === "company" ? `${keep}, l.${li("person")}` : `l.${li("company")}, ${keep}`}${role ? `, l.${li("role")}` : ""}, false
  from ${t("links")} l where l.${linkColumn} = ${drop}
  on conflict do nothing;
  delete from ${t("links")} l where l.${linkColumn} = ${drop};${ctx.has(spec.table, "roles") ? `\n  update ${t(spec.table)} x set ${col("roles")} = array(select distinct r from unnest(x.${col("roles")} || v_drop.${col("roles")}) r order by 1) where x.${col("id")} = ${keep};` : ""}${kind === "person" ? `${identityMergeMoves(names, keep, drop)}${personMergeMoves(ctx, keep, drop)}` : ""}`,
    record: (keep, drop) =>
      ctx.record({
        type: `${kind}.merged`,
        payload: `jsonb_build_object('organizationId', v_keep.${col("tenant")}, ${sqlString(spec.idKey)}, ${keep}, 'name', v_keep.${col("name")}, 'mergedId', ${drop})`,
        subject: `'${spec.subject}/' || ${keep}::text`,
        tenant: `v_keep.${col("tenant")}::text`,
        audit: {
          category: "data",
          targetType: kind,
          recordId: `${keep}::text`,
          targetLabel: `v_keep.${col("name")}`,
          summary: `'merged ' || v_drop.${col("name")} || ' into ' || v_keep.${col("name")}`,
        },
      }),
    returns: (keep) =>
      `(select ${partyJson(ctx, kind, "x")} from ${t(spec.table)} x where x.${col("id")} = ${keep})`,
  });
}

function listFunction(
  ctx: BlockSqlContext,
  names: PartyNames,
  kind: Kind,
): string {
  const spec = SPEC[kind];
  const { t, c, fn } = names;
  const col = (logical: string): string => c(spec.table, logical);
  const name = kind === "company" ? "list_companies" : "list_people";

  const searchable =
    kind === "company"
      ? `x.${col("name")} ilike v_like or x.${col("domain")} ilike v_like`
      : `x.${col("name")} ilike v_like or x.${col("email")} ilike v_like`;

  const roles = ctx.has(spec.table, "roles");
  const status = ctx.has(spec.table, "supplierStatus");

  return `
-- A page of the organization's active ${spec.table}, by name. search matches
-- the name and ${kind === "company" ? "domain" : "email"}; after_name and after_id continue after the
-- last row of the previous page. role keeps the ones with that role, and
-- supplier_status the suppliers in that status.
drop function if exists ${fn(name)}(${ctx.idType}, text, text, uuid, text, uuid, integer);
create or replace function ${fn(name)}(tenant ${ctx.idType}, search text, lifecycle text, owner uuid, after_name text, after_id uuid, page_size integer, role text default null, supplier_status text default null)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_like text := '%' || replace(replace(replace(coalesce(${name}.search, ''), '\\', '\\\\'), '%', '\\%'), '_', '\\_') || '%';
begin
  return coalesce((
    select jsonb_agg(${partyJson(ctx, kind, "p")} order by lower(p.${col("name")}), p.${col("id")})
    from (
      select x.* from ${t(spec.table)} x
      where x.${col("tenant")} = ${name}.tenant
        and x.${col("archivedAt")} is null
        and (${name}.search is null or ${searchable})
        and (${name}.lifecycle is null or ${asText(ctx, spec.table, `x.${col("lifecycle")}`)} = ${name}.lifecycle)
        and (${name}.owner is null or ${ctx.has(spec.table, "owner") ? `x.${col("owner")} = ${name}.owner` : "false"})
        and (${name}.role is null or ${roles ? `${name}.role = any (x.${col("roles")})` : "false"})
        and (${name}.supplier_status is null or ${status ? `x.${col("supplierStatus")} = ${name}.supplier_status` : "false"})
        and (${name}.after_name is null or (lower(x.${col("name")}), x.${col("id")}) > (lower(${name}.after_name), ${name}.after_id))
      order by lower(x.${col("name")}), x.${col("id")}
      limit ${pageSize(`${name}.page_size`, 50, 200)}
    ) p
  ), '[]'::jsonb);
end;
$$;
${userGrant(`${fn(name)}(${ctx.idType}, text, text, uuid, text, uuid, integer, text, text)`)}
`;
}

/**
 * `page_companies` and `page_people` (ADR 1077): the organization's active
 * parties as a keyset page, by name. They run as the caller, so row level
 * security hides what the caller can't read, as on the table.
 */
function pageFunction(
  ctx: BlockSqlContext,
  names: PartyNames,
  kind: Kind,
): string {
  const spec = SPEC[kind];
  const { t, c, fn } = names;
  const col = (logical: string): string => c(spec.table, logical);
  const has = (logical: string): boolean => ctx.has(spec.table, logical);
  const name = kind === "company" ? "page_companies" : "page_people";
  const idKey = { expr: `x.${col("id")}`, dir: "asc", type: "uuid" } as const;

  const nameKeys = [
    { expr: `lower(x.${col("name")})`, dir: "asc", type: "text" },
    idKey,
  ] as const;

  const lifecycle = asText(ctx, spec.table, `x.${col("lifecycle")}`);
  const second = kind === "company" ? "domain" : "email";

  const roleMatch = (): string =>
    `exists (select 1 from jsonb_array_elements_text(case when jsonb_typeof(v_filters -> 'role') = 'array' then v_filters -> 'role' else jsonb_build_array(v_filters ->> 'role') end) r where r = any (x.${col("roles")}))`;

  const page = {
    name,
    from: t(spec.table),
    alias: "x",
    where: [
      `x.${col("tenant")} = ${name}.tenant`,
      `x.${col("archivedAt")} is null`,
      filterAny("lifecycle", lifecycle),
      has("owner") ? filterAny("ownerId", `x.${col("owner")}::text`) : "true",
      has("roles")
        ? `(not ${filterSet("role")} or ${roleMatch()})`
        : `not ${filterSet("role")}`,
      has("supplierStatus")
        ? filterAny("supplierStatus", `x.${col("supplierStatus")}::text`)
        : `not ${filterSet("supplierStatus")}`,
      `(v_search is null or x.${col("name")} ilike v_search or x.${col(second)} ilike v_search)`,
    ],
    keys: nameKeys,
    sorts: {
      name: nameKeys,
      createdAt: [
        { expr: `x.${col("createdAt")}`, dir: "desc", type: "timestamptz" },
        idKey,
      ],
      updatedAt: [
        { expr: `x.${col("updatedAt")}`, dir: "desc", type: "timestamptz" },
        idKey,
      ],
    },
    facets: {
      lifecycle,
      ...(has("owner")
        ? { ownerId: `coalesce(x.${col("owner")}::text, '')` }
        : {}),
      ...(has("supplierStatus")
        ? { supplierStatus: `coalesce(x.${col("supplierStatus")}::text, '')` }
        : {}),
    },
    rowJson: partyJson(ctx, kind, "x"),
    defaultLimit: 50,
    maxLimit: 200,
    invalid: (message: string) => fail("PARTY_INVALID", message, "22023"),
  } as const;

  return `
-- The organization's active ${spec.table} as a keyset page, by name (ADR
-- 1077). It runs as the caller. filters is { lifecycle, ownerId, role,
-- supplierStatus (each a value or a list), search (name, ${second}), sort
-- (name, createdAt, updatedAt), direction, facet, count, limit, after,
-- paged, total, totalCap }.
create or replace function ${fn(name)}(tenant ${ctx.idType}, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(${name}.filters, '{}'::jsonb);
  v_search text := ${searchPattern()};
  ${listDeclare(page)}
begin
  ${listBody(page)}
end;
$$;
${userGrant(`${fn(name)}(${ctx.idType}, jsonb)`)}
`;
}

function getFunction(
  ctx: BlockSqlContext,
  names: PartyNames,
  kind: Kind,
): string {
  const spec = SPEC[kind];
  const { t, c, fn } = names;
  const col = (logical: string): string => c(spec.table, logical);
  const name = kind === "company" ? "get_company" : "get_person";

  return `
-- One active ${kind} by id, or null when it is archived, missing or hidden by
-- row level security.
create or replace function ${fn(name)}(id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select ${partyJson(ctx, kind, "x")} from ${t(spec.table)} x
  where x.${col("id")} = ${name}.id and x.${col("archivedAt")} is null
$$;
${userGrant(`${fn(name)}(uuid)`)}
`;
}

export function partyFunctions(
  ctx: BlockSqlContext,
  names: PartyNames,
): string {
  const { t, c, fn } = names;
  const li = (logical: string): string => c("links", logical);
  const co = (logical: string): string => c("companies", logical);
  const pe = (logical: string): string => c("people", logical);
  const role = ctx.has("links", "role");

  const linkPayload = (name: string): string =>
    `jsonb_build_object('organizationId', v_tenant, 'companyId', ${name}.company, 'personId', ${name}.person, 'role', v_role)`;

  const archived = (
    kind: Kind,
    verb: "archived" | "restored" = "archived",
  ): string => {
    const spec = SPEC[kind];

    return ctx.record({
      type: `${kind}.${verb}`,
      payload: `jsonb_build_object('organizationId', v_tenant, ${sqlString(spec.idKey)}, archive_${kind}.id, 'name', v_name)`,
      subject: `'${spec.subject}/' || archive_${kind}.id::text`,
      tenant: "v_tenant::text",
      audit: false,
    });
  };

  return `${saveFunction(ctx, names, "company")}${saveFunction(ctx, names, "person")}
${archiveFunction(ctx, names, "company").replace("__RECORD__", archived("company")).replace("__RESTORED__", archived("company", "restored"))}
${archiveFunction(ctx, names, "person").replace("__RECORD__", archived("person")).replace("__RESTORED__", archived("person", "restored"))}
-- Links a person to a company with a role, or changes the link. A primary
-- link replaces the company's previous primary contact.
create or replace function ${fn("set_company_person")}(company uuid, person uuid, role text, is_primary boolean)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tenant ${ctx.idType};
  v_role text := nullif(trim(set_company_person.role), '');
begin${
    role
      ? ""
      : `
  if v_role is not null then
    ${fail("PARTY_ROLE_UNSUPPORTED", `this ${ctx.tableName("links").name} table has no role column`, "22023")}
  end if;`
  }
  select x.${co("tenant")} into v_tenant from ${t("companies")} x
  join ${t("people")} p on p.${pe("id")} = set_company_person.person and p.${pe("tenant")} = x.${co("tenant")}
  where x.${co("id")} = set_company_person.company;
  if v_tenant is null then
    ${fail("PARTY_NOT_FOUND", "company or person not found in one organization", "P0002")}
  end if;
  ${partyGuard(names, "v_tenant", fail("PARTY_NOT_FOUND", "company or person not found in one organization", "P0002"), names.write)}
  if coalesce(set_company_person.is_primary, false) then
    update ${t("links")} l set ${li("isPrimary")} = false
    where l.${li("company")} = set_company_person.company and l.${li("person")} <> set_company_person.person and l.${li("isPrimary")};
  end if;
  insert into ${t("links")} (${li("tenant")}, ${li("company")}, ${li("person")}${role ? `, ${li("role")}` : ""}, ${li("isPrimary")})
  select x.${co("tenant")}, set_company_person.company, set_company_person.person${role ? ", v_role" : ""}, coalesce(set_company_person.is_primary, false)
  from ${t("companies")} x where x.${co("id")} = set_company_person.company
  on conflict (${li("company")}, ${li("person")}) do update set ${role ? `${li("role")} = excluded.${li("role")}, ` : ""}${li("isPrimary")} = excluded.${li("isPrimary")};
  ${ctx.record({
    type: "company.person_linked",
    payload: linkPayload("set_company_person"),
    subject: "'companies/' || set_company_person.company::text",
    tenant: "v_tenant::text",
    audit: false,
  })}
  return true;
end;
$$;
${userGrant(`${fn("set_company_person")}(uuid, uuid, text, boolean)`)}

create or replace function ${fn("delete_company_person")}(company uuid, person uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tenant ${ctx.idType};
  v_role text;
begin
  select l.${li("tenant")}, ${role ? `l.${li("role")}` : "null"} into v_tenant, v_role from ${t("links")} l
  where l.${li("company")} = delete_company_person.company and l.${li("person")} = delete_company_person.person;
  if v_tenant is null then
    return false;
  end if;
  ${partyGuard(names, "v_tenant", "return false;", names.write)}
  delete from ${t("links")} l where l.${li("company")} = delete_company_person.company and l.${li("person")} = delete_company_person.person;
  ${ctx.record({
    type: "company.person_unlinked",
    payload: linkPayload("delete_company_person"),
    subject: "'companies/' || delete_company_person.company::text",
    tenant: "v_tenant::text",
    audit: false,
  })}
  return true;
end;
$$;
${userGrant(`${fn("delete_company_person")}(uuid, uuid)`)}
${mergeFunction(ctx, names, "company")}${mergeFunction(ctx, names, "person")}${listFunction(ctx, names, "company")}${listFunction(ctx, names, "person")}${pageFunction(ctx, names, "company")}${pageFunction(ctx, names, "person")}${getFunction(ctx, names, "company")}${getFunction(ctx, names, "person")}
-- The people of a company with their role, primary contact first.
create or replace function ${fn("company_people_of")}(company uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(${partyJson(ctx, "person", "p")} || jsonb_build_object('role', ${role ? `l.${li("role")}` : "null"}, 'is_primary', l.${li("isPrimary")})
    order by l.${li("isPrimary")} desc, lower(p.${pe("name")}), p.${pe("id")}), '[]'::jsonb)
  from ${t("links")} l join ${t("people")} p on p.${pe("id")} = l.${li("person")}
  where l.${li("company")} = company_people_of.company and p.${pe("archivedAt")} is null
$$;
${userGrant(`${fn("company_people_of")}(uuid)`)}`;
}
