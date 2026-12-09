import type { BlockSqlContext, BlockSqlContractFunction } from "../context.ts";
import type { BlockSqlDefinition } from "../module-types.ts";

import {
  filterAny,
  listBody,
  listDeclare,
  searchPattern,
} from "../list-template.ts";
import { policy as makePolicy, renderPolicy } from "../policy.ts";
import {
  extraFieldsArg,
  fail,
  notDistinct,
  schemaPreamble,
  SERVICE_CALLER,
  serviceGrant,
  sha256HexSql,
  userGrant,
  withExtraFields,
  writeExtraColumns,
} from "../shared.ts";
import { appUniqueIndex, asText, lockModuleTable } from "./over-app.ts";
import { OPERATIONS } from "./permissions-model.ts";
import { brandOf, brandParts } from "./templates-brands.ts";
import {
  KEY_PATTERN,
  LANGUAGE_PATTERN,
  MAX_BODY_BYTES,
  MAX_SETTINGS_BYTES,
  NAMES,
  RESERVED,
  TYPE_PATTERN,
} from "./templates-names.ts";
import { recurringContract, recurringParts } from "./templates-recurring.ts";
import {
  forkUnpackSql,
  templateRowsSql,
  templateTypeCheck,
} from "./templates-rows.ts";
import { templateTypes } from "./templates-types.ts";
import { workflowParts } from "./templates-workflows.ts";

function build(ctx: BlockSqlContext): string {
  if (ctx.mode === "custom") {
    return "";
  }

  const id = ctx.idType;
  const fn = (name: string): string => ctx.fn(name);
  const t = ctx.table("templates");
  const ver = ctx.table("versions");
  const app = ctx.table("applications");
  const ct = (column: string): string => ctx.col("templates", column);
  const cv = (column: string): string => ctx.col("versions", column);
  const ca = (column: string): string => ctx.col("applications", column);

  const has = (table: string, logical: string): boolean =>
    ctx.has(table, logical);

  // A column of row, or fallback when the app maps it to null.
  const or = (
    table: string,
    row: string,
    logical: string,
    fallback = "null",
  ): string =>
    has(table, logical) ? `${row}.${ctx.col(table, logical)}` : fallback;

  // text when the column exists.
  const also = (table: string, logical: string, text: () => string): string =>
    has(table, logical) ? text() : "";

  // "<column> <definition>," as a line of create table, when it exists.
  const column = (
    table: string,
    logical: string,
    definition: () => string,
  ): string =>
    has(table, logical)
      ? `  ${ctx.col(table, logical)} ${definition()},\n`
      : "";

  // The columns and values of an insert, for the columns that exist.
  const insert = (
    table: string,
    pairs: readonly (readonly [string, string])[],
  ): { readonly columns: string; readonly values: readonly string[] } => {
    const kept = pairs.filter(([logical]) => has(table, logical));

    return {
      columns: kept.map(([logical]) => ctx.col(table, logical)).join(", "),
      values: kept.map(([, value]) => value),
    };
  };

  // A system template has no tenant; the scope column, when the app keeps
  // one, says so too.
  const system = (prefix: string): string =>
    has("templates", "scope")
      ? `${prefix}${ct("scope")} = 'system'`
      : `${prefix}${ct("tenant")} is null`;

  const unsupported = (thing: string): string =>
    fail(
      `TEMPLATE_${thing.toUpperCase().replaceAll(" ", "_")}_UNSUPPORTED`,
      `this templates table has no ${thing} column`,
      "22023",
    );

  const read = ctx.permission("read", OPERATIONS["templates.read"]);
  const apply = ctx.permission("apply", OPERATIONS["templates.apply"]);
  const manage = ctx.permission("manage", OPERATIONS["templates.manage"]);
  const extras = ctx.extraColumns("templates", RESERVED);
  const extra = extraFieldsArg(extras);
  const brand = brandOf(ctx);
  const brands = brandParts(ctx, brand, read);

  // Whether the template at prefix is visible in tenant: a system starter,
  // the tenant's own, or a starter of the tenant's brand.
  const visibleIn = (prefix: string, tenant: string): string =>
    `(${system(prefix)} or ${prefix}${ct("tenant")} = ${tenant}${brands.visible(prefix, tenant)})`;

  const builder = ctx.installed("workflow-editor")
    ? ctx.of("workflow-editor")
    : undefined;

  const schemas = ctx.installed("jsonb-schemas");

  // A system template only the service role changes; a tenant's needs
  // templates.manage there.
  const mayManage = (tenant: string): string =>
    `(${SERVICE_CALLER} or (${tenant} is not null and ${ctx.scope.can(tenant, manage)}))`;

  // Whether the caller may read the template at prefix, as the read policy
  // decides. A template they can't read answers as missing, so an id never
  // tells another organization's templates apart from absent ones.
  const seen = (prefix: string): string =>
    `(${SERVICE_CALLER} or (${prefix}${ct("tenant")} is not null and ${ctx.scope.can(`${prefix}${ct("tenant")}`, read)}) or (${system(prefix)} and exists (select ${ctx.scope.ids(read)}))${brands.readableAt(prefix)})`;

  const readable = `${ct("tenant")} in (select ${ctx.scope.ids(read)})
    or (${system("")} and exists (select ${ctx.scope.ids(read)}))${brands.readable}`;

  // The template's newest published version.
  const published = (template: string): string =>
    `(select y.${cv("version")} from ${ver} y where y.${cv("template")} = ${template} and y.${cv("publishedAt")} is not null order by y.${cv("version")} desc limit 1)`;

  const templateJson = (alias: string): string =>
    withExtraFields(
      `jsonb_build_object(
    'id', ${alias}.${ct("id")},
    'tenant', ${alias}.${ct("tenant")},
    'scope', ${has("templates", "scope") ? `${alias}.${ct("scope")}` : `case when ${alias}.${ct("tenant")} is null then 'system' else 'tenant' end`},${
      brand === undefined
        ? ""
        : `
    'brand', ${alias}.${ct("brand")},`
    }
    'key', ${or("templates", alias, "key")},
    'type', ${alias}.${ct("type")},
    'name', ${alias}.${ct("name")},
    'language', ${alias}.${ct("language")},
    'isDefault', ${or("templates", alias, "isDefault", "false")},
    'settings', ${or("templates", alias, "settings", "'{}'::jsonb")},
    'forkedFrom', ${or("templates", alias, "forkedFrom")},
    'forkedFromVersion', ${or("templates", alias, "forkedFromVersion")},
    'publishedVersion', ${published(`${alias}.${ct("id")}`)},
    'upstreamVersion', ${has("templates", "forkedFrom") ? `case when ${alias}.${ct("forkedFrom")} is not null then ${published(`${alias}.${ct("forkedFrom")}`)} end` : "null"},
    'createdBy', ${or("templates", alias, "createdBy")},
    'createdAt', ${alias}.${ct("createdAt")},
    'updatedAt', ${alias}.${ct("updatedAt")}
  )`,
      alias,
      extras,
    );

  const versionJson = (alias: string, full: boolean): string =>
    `jsonb_build_object(
    'id', ${alias}.${cv("id")},
    'template', ${alias}.${cv("template")},
    'version', ${alias}.${cv("version")},
    'hash', ${alias}.${cv("hash")},
    'publishedAt', ${alias}.${cv("publishedAt")},
    'createdBy', ${or("versions", alias, "createdBy")},
    'createdAt', ${alias}.${cv("createdAt")}${
      full
        ? `,
    'body', ${alias}.${cv("body")}`
        : ""
    }
  )`;

  const applicationJson = (alias: string): string => `jsonb_build_object(
    'id', ${alias}.${ca("id")},
    'template', ${alias}.${ca("template")},
    'version', ${alias}.${ca("version")},
    'tenant', ${alias}.${ca("tenant")},
    'subjectType', ${alias}.${ca("subjectType")},
    'subjectId', ${alias}.${ca("subjectId")},
    'appliedBy', ${or("applications", alias, "appliedBy")},
    'appliedAt', ${alias}.${ca("appliedAt")}
  )`;

  const created = insert("templates", [
    ["tenant", "upsert_template.tenant"],
    [
      "scope",
      has("templates", "scope")
        ? ctx.cast(
            "templates",
            "scope",
            "case when upsert_template.tenant is null then 'system' else 'tenant' end",
          )
        : "",
    ],
    ["type", "upsert_template.type"],
    ["name", "upsert_template.name"],
    ["language", "coalesce(upsert_template.language, 'en')"],
    ["settings", "coalesce(upsert_template.settings, '{}'::jsonb)"],
    ["createdBy", "(select auth.uid())"],
  ]);

  const forked = insert("templates", [
    ["tenant", "fork_template.tenant"],
    ["scope", "'tenant'"],
    ["type", `v_src.${ct("type")}`],
    ["name", `v_src.${ct("name")}`],
    ["language", `v_src.${ct("language")}`],
    ["settings", or("templates", "v_src", "settings")],
    ["forkedFrom", `v_src.${ct("id")}`],
    ["forkedFromVersion", `v_version.${cv("version")}`],
    ["createdBy", "(select auth.uid())"],
  ]);

  const starter = insert("templates", [
    ["tenant", "null"],
    [
      "scope",
      brand === undefined
        ? "'system'"
        : ctx.cast(
            "templates",
            "scope",
            `case when ${brands.starter} is null then 'system' else 'brand' end`,
          ),
    ],
    ...(brand === undefined ? [] : [["brand", brands.starter] as const]),
    ["key", "v_starter ->> 'key'"],
    ["type", "v_starter ->> 'type'"],
    ["name", "v_starter ->> 'name'"],
    ["language", "coalesce(v_starter ->> 'language', 'en')"],
    ["settings", "coalesce(v_starter -> 'settings', '{}'::jsonb)"],
  ]);

  const split = starter.values.length - (has("templates", "settings") ? 2 : 1);

  const syncLoop =
    (): string => `  for v_starter in select value from jsonb_array_elements(sync_templates.starters) loop
    if coalesce(v_starter ->> 'key', '') !~ ${KEY_PATTERN} or not (v_starter ? 'body') then
      ${fail("TEMPLATE_INVALID", "Each starter needs a key and a body", "22023")}
    end if;
${
  brand === undefined
    ? `    if v_starter ? 'brand' then
      ${unsupported("brand")}
    end if;
`
    : ""
}    select * into v_row from ${t} x where x.${ct("tenant")} is null${brand === undefined ? "" : ` and x.${ct("brand")} is not distinct from ${brands.starter}`} and x.${ct("key")} = v_starter ->> 'key' for update;
    if not found then
      insert into ${t} (${starter.columns})
      values (${starter.values.slice(0, split).join(", ")},
        ${starter.values.slice(split).join(", ")})
      returning * into v_row;
    else
      update ${t} x set
        ${ct("type")} = coalesce(v_starter ->> 'type', x.${ct("type")}),
        ${ct("name")} = coalesce(v_starter ->> 'name', x.${ct("name")}),
        ${ct("language")} = coalesce(v_starter ->> 'language', x.${ct("language")}),
${also("templates", "settings", () => `        ${ct("settings")} = coalesce(v_starter -> 'settings', x.${ct("settings")}),\n`)}        ${ct("updatedAt")} = now()
      where x.${ct("id")} = v_row.${ct("id")}
      returning * into v_row;
    end if;
    v_hash := ${sha256HexSql("(v_starter -> 'body')::text")};
    if v_hash is distinct from (select y.${cv("hash")} from ${ver} y
        where y.${cv("template")} = v_row.${ct("id")} and y.${cv("publishedAt")} is not null
        order by y.${cv("version")} desc limit 1) then
      delete from ${ver} y where y.${cv("template")} = v_row.${ct("id")} and y.${cv("publishedAt")} is null;
      insert into ${ver} (${cv("template")}, ${cv("version")}, ${cv("body")}, ${cv("hash")}, ${cv("publishedAt")})
      values (
        v_row.${ct("id")},
        coalesce((select max(y.${cv("version")}) from ${ver} y where y.${cv("template")} = v_row.${ct("id")}), 0) + 1,
        v_starter -> 'body',
        v_hash,
        now()
      )
      returning * into v_version;
      v_count := v_count + 1;
      ${ctx.record({
        type: "template.published",
        payload: `jsonb_build_object('organizationId', null, 'id', v_row.${ct("id")}, 'versionId', v_version.${cv("id")}, 'version', v_version.${cv("version")}, 'type', v_row.${ct("type")})`,
        subject: `'templates/' || v_row.${ct("id")}::text`,
        audit: false,
      })}
    end if;
  end loop;
  return v_count;
`;

  // The tenant's own first, then its brand's starters, then the system ones.
  const listOrder =
    brand === undefined
      ? has("templates", "scope")
        ? `${asText(ctx, "templates", `x.${ct("scope")}`)} desc`
        : `x.${ct("tenant")} is null`
      : `case x.${ct("scope")}::text when 'tenant' then 0 when 'brand' then 1 else 2 end`;

  const templateScope = has("templates", "scope")
    ? asText(ctx, "templates", `x.${ct("scope")}`)
    : `case when x.${ct("tenant")} is null then 'system' else 'tenant' end`;

  const templateIdKey = {
    expr: `x.${ct("id")}`,
    dir: "asc",
    type: "uuid",
  } as const;

  const templateNameKeys = [
    { expr: `lower(x.${ct("name")})`, dir: "asc", type: "text" },
    templateIdKey,
  ] as const;

  const templatePage = {
    name: "page_templates",
    from: t,
    alias: "x",
    where: [
      visibleIn("x.", "page_templates.tenant"),
      filterAny("type", `x.${ct("type")}`),
      filterAny("language", `x.${ct("language")}`),
      filterAny("scope", templateScope),
      ...(has("templates", "isDefault")
        ? [filterAny("isDefault", `x.${ct("isDefault")}::text`)]
        : []),
      `(v_search is null or x.${ct("name")} ilike v_search${has("templates", "key") ? ` or x.${ct("key")} ilike v_search` : ""})`,
    ],
    keys: templateNameKeys,
    sorts: {
      name: templateNameKeys,
      createdAt: [
        { expr: `x.${ct("createdAt")}`, dir: "desc", type: "timestamptz" },
        templateIdKey,
      ],
      updatedAt: [
        { expr: `x.${ct("updatedAt")}`, dir: "desc", type: "timestamptz" },
        templateIdKey,
      ],
    },
    facets: {
      type: `x.${ct("type")}`,
      language: `x.${ct("language")}`,
      scope: templateScope,
    },
    rowJson: templateJson("x"),
    defaultLimit: 50,
    maxLimit: 200,
    invalid: (message: string) => fail("TEMPLATE_INVALID", message, "22023"),
  } as const;

  const workflows =
    builder === undefined
      ? undefined
      : workflowParts(ctx, { builder, schemas, mayManage, seen });

  return `${schemaPreamble(ctx)}
create extension if not exists pgcrypto with schema extensions;

-- Templates of a type (an invoice, a project, an email): a tenant's own, or
-- a system starter (no tenant) that sync_templates keeps by key and tenants
-- fork, or with options.brand a starter of one brand. forked_from: the template and version a fork copied.
create table if not exists ${t} (
  ${ct("id")} uuid primary key default gen_random_uuid(),
  ${ct("tenant")} ${id},
${column("templates", "scope", () => `text not null default 'tenant' check (${ct("scope")} in ('tenant', 'system'))`)}${column("templates", "key", () => `text check (${ct("key")} ~ ${KEY_PATTERN})`)}  ${ct("type")} text not null check (${ct("type")} ~ ${TYPE_PATTERN}),
  ${ct("name")} text not null check (length(${ct("name")}) between 1 and 200),
  ${ct("language")} text not null default 'en' check (${ct("language")} ~ ${LANGUAGE_PATTERN}),
${column("templates", "isDefault", () => "boolean not null default false")}${column(
    "templates",
    "settings",
    () => `jsonb not null default '{}'::jsonb
    check (jsonb_typeof(${ct("settings")}) = 'object' and pg_column_size(${ct("settings")}) <= ${String(MAX_SETTINGS_BYTES)})`,
  )}${column("templates", "forkedFrom", () => `uuid references ${t} (${ct("id")}) on delete set null`)}${column("templates", "forkedFromVersion", () => `integer check (${ct("forkedFromVersion")} > 0)`)}${column("templates", "createdBy", () => "uuid references auth.users (id) on delete set null")}  ${ct("createdAt")} timestamptz not null default now(),
  ${ct("updatedAt")} timestamptz not null default now()${also(
    "templates",
    "scope",
    () => `,
  constraint ${ctx.naming.rename("templates_system_check")} check ((${ct("scope")} = 'system') = (${ct("tenant")} is null))`,
  )}
);${brands.ddl}
${also("templates", "key", () => `create unique index if not exists ${brands.index("key")} on ${t} (${brands.keyColumns}, ${ct("key")}) nulls not distinct where ${ct("key")} is not null;\n`)}${also("templates", "isDefault", () => `create unique index if not exists ${brands.index("default")} on ${t} (${brands.keyColumns}, ${ct("type")}, ${ct("language")}) nulls not distinct where ${ct("isDefault")};\n`)}create index if not exists ${ctx.naming.rename("templates_type_idx")} on ${t} (${ct("tenant")}, ${ct("type")});
${also("templates", "forkedFrom", () => `create index if not exists ${ctx.naming.rename("templates_forked_from_idx")} on ${t} (${ct("forkedFrom")}) where ${ct("forkedFrom")} is not null;\n`)}${also("templates", "createdBy", () => `create index if not exists ${ctx.naming.rename("templates_created_by_idx")} on ${t} (${ct("createdBy")});\n`)}${lockModuleTable(ctx, "templates", { read: true })}
${renderPolicy(makePolicy({ table: t, name: ctx.naming.rename("templates_read"), command: "select", roles: ["authenticated"], using: readable }), { target: t })}

-- Numbered snapshots of a template's body: at most one draft, and published
-- versions that never change. hash: the SHA-256 of the body as text.
create table if not exists ${ver} (
  ${cv("id")} uuid primary key default gen_random_uuid(),
  ${cv("template")} uuid not null references ${t} (${ct("id")}) on delete cascade,
  ${cv("version")} integer not null check (${cv("version")} > 0),
  ${cv("body")} jsonb not null check (pg_column_size(${cv("body")}) <= ${String(MAX_BODY_BYTES)}),
  ${cv("hash")} text not null,
  ${cv("publishedAt")} timestamptz,
${column("versions", "createdBy", () => "uuid references auth.users (id) on delete set null")}  ${cv("createdAt")} timestamptz not null default now(),
  constraint ${ctx.naming.rename("template_versions_template_version_key")} unique (${cv("template")}, ${cv("version")})
);
create unique index if not exists ${ctx.naming.rename("template_versions_one_draft_idx")} on ${ver} (${cv("template")}) where ${cv("publishedAt")} is null;${appUniqueIndex(ctx, "versions", ["template", "version"])}
${also("versions", "createdBy", () => `create index if not exists ${ctx.naming.rename("template_versions_created_by_idx")} on ${ver} (${cv("createdBy")});\n`)}${lockModuleTable(ctx, "versions", { read: true })}
${renderPolicy(makePolicy({ table: ver, name: ctx.naming.rename("template_versions_read"), command: "select", roles: ["authenticated"], using: `exists (select 1 from ${t} x where x.${ct("id")} = ${cv("template")})` }), { target: ver })}

-- Each time a published version created a record, and which one.
create table if not exists ${app} (
  ${ca("id")} uuid primary key default gen_random_uuid(),
  ${ca("template")} uuid not null references ${t} (${ct("id")}) on delete cascade,
  ${ca("version")} uuid not null references ${ver} (${cv("id")}) on delete cascade,
  ${ca("tenant")} ${id} not null,
  ${ca("subjectType")} text not null check (length(${ca("subjectType")}) between 1 and 100),
  ${ca("subjectId")} text not null check (length(${ca("subjectId")}) between 1 and 200),
${column("applications", "appliedBy", () => "uuid references auth.users (id) on delete set null")}  ${ca("appliedAt")} timestamptz not null default now()
);
create index if not exists ${ctx.naming.rename("template_applications_tenant_idx")} on ${app} (${ca("tenant")}, ${ca("appliedAt")} desc);
create index if not exists ${ctx.naming.rename("template_applications_template_idx")} on ${app} (${ca("template")});
create index if not exists ${ctx.naming.rename("template_applications_version_idx")} on ${app} (${ca("version")});
create index if not exists ${ctx.naming.rename("template_applications_subject_idx")} on ${app} (${ca("subjectType")}, ${ca("subjectId")});
${also("applications", "appliedBy", () => `create index if not exists ${ctx.naming.rename("template_applications_applied_by_idx")} on ${app} (${ca("appliedBy")});\n`)}${lockModuleTable(ctx, "applications", { read: true })}
${renderPolicy(makePolicy({ table: app, name: ctx.naming.rename("template_applications_read"), command: "select", roles: ["authenticated"], using: `${ca("tenant")} in (select ${ctx.scope.ids(read)})` }), { target: app })}
${workflows?.ddl ?? ""}
-- Creates a template (template_id null) or renames it and replaces its
-- settings. tenant null saves a system template, which only the service
-- role may; a tenant's needs templates.manage there.
-- fields: the extra columns (columns your schema files add) to set.
${extra.drop(fn("upsert_template"), `uuid, ${id}, text, text, text, jsonb`)}
create or replace function ${fn("upsert_template")}(template_id uuid, tenant ${id}, type text, name text, language text, settings jsonb${extra.param})
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row ${t}%rowtype;
begin
  if upsert_template.settings is not null and jsonb_typeof(upsert_template.settings) <> 'object' then
    ${fail("TEMPLATE_INVALID", "settings must be an object", "22023")}
  end if;${
    has("templates", "settings")
      ? ""
      : `
  if upsert_template.settings is not null then
    ${unsupported("settings")}
  end if;`
  }
  if upsert_template.template_id is not null then
    select * into v_row from ${t} x where x.${ct("id")} = upsert_template.template_id for update;
    if not found or v_row.${ct("tenant")} is distinct from upsert_template.tenant then
      ${fail("TEMPLATE_NOT_FOUND", "No such template", "P0002")}
    end if;
  end if;
  if not ${mayManage("upsert_template.tenant")} then
    ${fail("TEMPLATE_FORBIDDEN", "You may not change templates here")}
  end if;
  if upsert_template.template_id is null and (upsert_template.type is null or upsert_template.type !~ ${TYPE_PATTERN}) then
    ${fail("TEMPLATE_INVALID", "type must be lower-case letters, digits, dots, dashes or underscores", "22023")}
  end if;${templateTypeCheck(ctx)}
  if upsert_template.template_id is null and upsert_template.name is null then
    ${fail("TEMPLATE_INVALID", "A template needs a name", "22023")}
  end if;
  ${ctx.hook("before_template_save", [
    [id, "upsert_template.tenant"],
    ["text", `coalesce(upsert_template.type, v_row.${ct("type")})`],
    ["jsonb", "upsert_template.settings"],
  ])}
  if upsert_template.template_id is null then
    insert into ${t} (${created.columns})
    values (
      ${created.values.join(",\n      ")}
    )
    returning * into v_row;
  else
    update ${t} x set
      ${ct("name")} = coalesce(upsert_template.name, x.${ct("name")}),
      ${ct("language")} = coalesce(upsert_template.language, x.${ct("language")}),${also(
        "templates",
        "settings",
        () => `
      ${ct("settings")} = coalesce(upsert_template.settings, x.${ct("settings")}),`,
      )}${also(
        "templates",
        "isDefault",
        () => `
      ${ct("isDefault")} = x.${ct("isDefault")} and coalesce(upsert_template.language, x.${ct("language")}) = x.${ct("language")},`,
      )}
      ${ct("updatedAt")} = now()
    where x.${ct("id")} = upsert_template.template_id
    returning * into v_row;
  end if;${
    extras.length === 0
      ? ""
      : `${writeExtraColumns(t, extras, "upsert_template.fields", `x.${ct("id")} = v_row.${ct("id")}`)}
  select * into v_row from ${t} x where x.${ct("id")} = v_row.${ct("id")};`
  }
  ${ctx.hook("after_template_save", [["uuid", `v_row.${ct("id")}`]])}
  return ${templateJson("v_row")};
end;
$$;
${userGrant(`${fn("upsert_template")}(uuid, ${id}, text, text, text, jsonb${extra.type})`)}

-- The tenant's templates and the system ones (only the system ones without
-- a tenant), filtered by type and language, defaults first.
create or replace function ${fn("templates_list")}(tenant ${id}, type text, language text)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(${templateJson("x")}
    order by ${also("templates", "isDefault", () => `x.${ct("isDefault")} desc, `)}${listOrder}, x.${ct("name")}, x.${ct("id")}), '[]'::jsonb)
  from ${t} x
  where ${visibleIn("x.", "templates_list.tenant")}
    and (templates_list.type is null or x.${ct("type")} = templates_list.type)
    and (templates_list.language is null or x.${ct("language")} = templates_list.language)
$$;
${userGrant(`${fn("templates_list")}(${id}, text, text)`)}

-- A keyset page of the templates the tenant sees: its own, its brand's and the
-- system starters, by name (ADR 1077). Row security decides what the caller
-- sees. filters is { type, language, scope${has("templates", "isDefault") ? ", isDefault" : ""} (each a value or a list),
-- search, sort (name, createdAt, updatedAt), direction, facet, count, limit,
-- after, offset, paged, total, totalCap }.
create or replace function ${fn("page_templates")}(tenant ${id}, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_templates.filters, '{}'::jsonb);
  v_search text := ${searchPattern()};
  ${listDeclare(templatePage)}
begin
  ${listBody(templatePage)}
end;
$$;
${userGrant(`${fn("page_templates")}(${id}, jsonb)`)}

-- One template with its newest published version and its draft, bodies
-- included; null when the caller can't read it.
create or replace function ${fn("template_get")}(template_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select ${templateJson("x")} || jsonb_build_object(
    'published', (select ${versionJson("y", true)} from ${ver} y
      where y.${cv("template")} = x.${ct("id")} and y.${cv("publishedAt")} is not null
      order by y.${cv("version")} desc limit 1),
    'draft', (select ${versionJson("y", true)} from ${ver} y
      where y.${cv("template")} = x.${ct("id")} and y.${cv("publishedAt")} is null))
  from ${t} x
  where x.${ct("id")} = template_get.template_id
$$;
${userGrant(`${fn("template_get")}(uuid)`)}

-- Many templates with their newest published version and draft in one read,
-- in the order requested. One the caller can't read has no entry.
create or replace function ${fn("templates_get_many")}(template_ids uuid[])
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(${templateJson("x")} || jsonb_build_object(
    'published', (select ${versionJson("y", true)} from ${ver} y
      where y.${cv("template")} = x.${ct("id")} and y.${cv("publishedAt")} is not null
      order by y.${cv("version")} desc limit 1),
    'draft', (select ${versionJson("y", true)} from ${ver} y
      where y.${cv("template")} = x.${ct("id")} and y.${cv("publishedAt")} is null))
    order by array_position(templates_get_many.template_ids, x.${ct("id")})), '[]'::jsonb)
  from ${t} x
  where x.${ct("id")} = any (templates_get_many.template_ids)
$$;
${userGrant(`${fn("templates_get_many")}(uuid[])`)}

create or replace function ${fn("delete_template")}(template_id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row ${t}%rowtype;
begin
  select * into v_row from ${t} x where x.${ct("id")} = delete_template.template_id;
  if not found or not ${seen("v_row.")} then
    return false;
  end if;
  if not ${mayManage(`v_row.${ct("tenant")}`)} then
    ${fail("TEMPLATE_FORBIDDEN", "You may not remove this template")}
  end if;
  delete from ${t} x where x.${ct("id")} = delete_template.template_id;
  return true;
end;
$$;
${userGrant(`${fn("delete_template")}(uuid)`)}

-- Saves body as the template's draft: updates the open one, or opens one
-- numbered after the last version.
create or replace function ${fn("upsert_template_draft")}(template_id uuid, body jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_tpl ${t}%rowtype;
  v_row ${ver}%rowtype;
begin
  select * into v_tpl from ${t} x where x.${ct("id")} = upsert_template_draft.template_id for update;
  if not found or not ${seen("v_tpl.")} then
    ${fail("TEMPLATE_NOT_FOUND", "No such template", "P0002")}
  end if;
  if not ${mayManage(`v_tpl.${ct("tenant")}`)} then
    ${fail("TEMPLATE_FORBIDDEN", "You may not edit this template")}
  end if;
  if upsert_template_draft.body is null then
    ${fail("TEMPLATE_INVALID", "A template version needs a body", "22023")}
  end if;
  update ${ver} x set
    ${cv("body")} = upsert_template_draft.body,
    ${cv("hash")} = ${sha256HexSql("upsert_template_draft.body::text")}
  where x.${cv("template")} = upsert_template_draft.template_id and x.${cv("publishedAt")} is null
  returning * into v_row;
  if not found then
    insert into ${ver} (${cv("template")}, ${cv("version")}, ${cv("body")}, ${cv("hash")}${also("versions", "createdBy", () => `, ${cv("createdBy")}`)})
    values (
      upsert_template_draft.template_id,
      coalesce((select max(y.${cv("version")}) from ${ver} y where y.${cv("template")} = upsert_template_draft.template_id), 0) + 1,
      upsert_template_draft.body,
      ${sha256HexSql("upsert_template_draft.body::text")}${also(
        "versions",
        "createdBy",
        () => `,
      (select auth.uid())`,
      )}
    )
    returning * into v_row;
  end if;
  update ${t} x set ${ct("updatedAt")} = now() where x.${ct("id")} = upsert_template_draft.template_id;
  return ${versionJson("v_row", true)};
end;
$$;
${userGrant(`${fn("upsert_template_draft")}(uuid, jsonb)`)}

-- Publishes the template's draft. Applications use the newest published
-- version; published versions never change.
create or replace function ${fn("publish_template_version")}(template_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_tpl ${t}%rowtype;
  v_row ${ver}%rowtype;
begin
  select * into v_tpl from ${t} x where x.${ct("id")} = publish_template_version.template_id for update;
  if not found or not ${seen("v_tpl.")} then
    ${fail("TEMPLATE_NOT_FOUND", "No such template", "P0002")}
  end if;
  if not ${mayManage(`v_tpl.${ct("tenant")}`)} then
    ${fail("TEMPLATE_FORBIDDEN", "You may not publish this template")}
  end if;
  update ${ver} x set ${cv("publishedAt")} = now()
  where x.${cv("template")} = publish_template_version.template_id and x.${cv("publishedAt")} is null
  returning * into v_row;
  if not found then
    ${fail("TEMPLATE_NO_DRAFT", "This template has no draft to publish", "P0002")}
  end if;
  update ${t} x set ${ct("updatedAt")} = now() where x.${ct("id")} = publish_template_version.template_id;
  ${ctx.record({
    type: "template.published",
    payload: `jsonb_build_object('organizationId', v_tpl.${ct("tenant")}, 'id', v_tpl.${ct("id")}, 'versionId', v_row.${cv("id")}, 'version', v_row.${cv("version")}, 'type', v_tpl.${ct("type")})`,
    subject: `'templates/' || v_tpl.${ct("id")}::text`,
    tenant: `v_tpl.${ct("tenant")}`,
    audit: {
      category: "configuration",
      targetType: "template",
      recordId: `v_tpl.${ct("id")}::text`,
      targetLabel: `v_tpl.${ct("name")}`,
    },
  })}
  return ${versionJson("v_row", true)};
end;
$$;
${userGrant(`${fn("publish_template_version")}(uuid)`)}

create or replace function ${fn("template_versions_list")}(template_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(${versionJson("y", false)} order by y.${cv("version")} desc), '[]'::jsonb)
  from ${ver} y where y.${cv("template")} = template_versions_list.template_id
$$;
${userGrant(`${fn("template_versions_list")}(uuid)`)}

-- One default per tenant, type and language.
create or replace function ${fn("set_default_template")}(template_id uuid, on_default boolean)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row ${t}%rowtype;
begin
  select * into v_row from ${t} x where x.${ct("id")} = set_default_template.template_id for update;
  if not found or not ${seen("v_row.")} then
    ${fail("TEMPLATE_NOT_FOUND", "No such template", "P0002")}
  end if;
  if not ${mayManage(`v_row.${ct("tenant")}`)} then
    ${fail("TEMPLATE_FORBIDDEN", "You may not change this template")}
  end if;
${
  has("templates", "isDefault")
    ? `  if set_default_template.on_default then
    update ${t} x set ${ct("isDefault")} = false, ${ct("updatedAt")} = now()
    where ${notDistinct(`x.${ct("tenant")}`, `v_row.${ct("tenant")}`)}${
      brand === undefined
        ? ""
        : `
      and ${notDistinct(`x.${ct("brand")}`, `v_row.${ct("brand")}`)}`
    }
      and x.${ct("type")} = v_row.${ct("type")} and x.${ct("language")} = v_row.${ct("language")}
      and x.${ct("isDefault")} and x.${ct("id")} <> v_row.${ct("id")};
  end if;
  update ${t} x set ${ct("isDefault")} = coalesce(set_default_template.on_default, false), ${ct("updatedAt")} = now()
  where x.${ct("id")} = set_default_template.template_id;
  return true;`
    : `  ${unsupported("default")}`
}
end;
$$;
${userGrant(`${fn("set_default_template")}(uuid, boolean)`)}

-- Copies the newest published version of source (a system template, or one
-- in tenant) into a new template in tenant, published as its version 1, and
-- records the version it copied. templates.manage in tenant.
create or replace function ${fn("fork_template")}(source uuid, tenant ${id})
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_src ${t}%rowtype;
  v_version ${ver}%rowtype;
  v_row ${t}%rowtype;
begin
  select * into v_src from ${t} x where x.${ct("id")} = fork_template.source;
  if not found or not ${visibleIn("v_src.", "fork_template.tenant")} then
    ${fail("TEMPLATE_NOT_FOUND", "No such template", "P0002")}
  end if;
  if fork_template.tenant is null or not ${mayManage("fork_template.tenant")} then
    ${fail("TEMPLATE_FORBIDDEN", "You may not create templates here")}
  end if;
  select * into v_version from ${ver} y
  where y.${cv("template")} = fork_template.source and y.${cv("publishedAt")} is not null
  order by y.${cv("version")} desc limit 1;
  if not found then
    ${fail("TEMPLATE_NOT_PUBLISHED", "This template has no published version", "P0002")}
  end if;
  insert into ${t} (${forked.columns})
  values (${forked.values.join(", ")})
  returning * into v_row;
  insert into ${ver} (${cv("template")}, ${cv("version")}, ${cv("body")}, ${cv("hash")}, ${cv("publishedAt")}${also("versions", "createdBy", () => `, ${cv("createdBy")}`)})
  values (v_row.${ct("id")}, 1, v_version.${cv("body")}, v_version.${cv("hash")}, now()${also("versions", "createdBy", () => ", (select auth.uid())")});
${workflows?.forkCopy ?? ""}${forkUnpackSql(ctx)}
  return ${templateJson("v_row")};
end;
$$;
${userGrant(`${fn("fork_template")}(uuid, ${id})`)}

-- Upserts the system templates by key from starters, a JSON array of
-- { key, type, name, language?, settings?, body }, and publishes a new
-- version of each whose body changed. Returns how many it published.
create or replace function ${fn("sync_templates")}(starters jsonb)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_starter jsonb;
  v_row ${t}%rowtype;
  v_hash text;
  v_version ${ver}%rowtype;
  v_count integer := 0;
begin
  if jsonb_typeof(sync_templates.starters) <> 'array' then
    ${fail("TEMPLATE_INVALID", "starters must be an array", "22023")}
  end if;
${has("templates", "key") ? syncLoop() : `  ${unsupported("key")}\n  return 0;\n`}end;
$$;
${serviceGrant(`${fn("sync_templates")}(jsonb)`)}

-- What applying template in tenant needs: the template, its newest
-- published version with the body, and the enabled workflow attachments,
-- each input checked against the published version's input_schema
-- (TEMPLATE_WORKFLOW_INPUT_INVALID). templates.apply in tenant.
create or replace function ${fn("template_apply_target")}(template_id uuid, tenant ${id})
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_tpl ${t}%rowtype;
  v_version ${ver}%rowtype;
  v_workflows jsonb := '[]'::jsonb;
begin
  if template_apply_target.tenant is null then
    ${fail("TEMPLATE_INVALID", "Applying a template needs a tenant", "22023")}
  end if;
  if not (${SERVICE_CALLER} or ${ctx.scope.can("template_apply_target.tenant", apply)}) then
    ${fail("TEMPLATE_FORBIDDEN", "You may not apply templates here")}
  end if;
  select * into v_tpl from ${t} x where x.${ct("id")} = template_apply_target.template_id;
  if not found or not ${visibleIn("v_tpl.", "template_apply_target.tenant")} then
    ${fail("TEMPLATE_NOT_FOUND", "No such template", "P0002")}
  end if;
  select * into v_version from ${ver} y
  where y.${cv("template")} = v_tpl.${ct("id")} and y.${cv("publishedAt")} is not null
  order by y.${cv("version")} desc limit 1;
  if not found then
    ${fail("TEMPLATE_NOT_PUBLISHED", "This template has no published version", "P0002")}
  end if;
${workflows?.applyTarget ?? ""}
  return jsonb_build_object(
    'template', ${templateJson("v_tpl")},
    'version', ${versionJson("v_version", true)},
    'workflows', v_workflows
  );
end;
$$;
${userGrant(`${fn("template_apply_target")}(uuid, ${id})`)}

-- Records that version of template created subject_type/subject_id in
-- tenant. templates.apply in tenant.
create or replace function ${fn("record_template_application")}(template_id uuid, version_id uuid, tenant ${id}, subject_type text, subject_id text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_tpl ${t}%rowtype;
  v_row ${app}%rowtype;
begin
  if record_template_application.tenant is null then
    ${fail("TEMPLATE_INVALID", "Applying a template needs a tenant", "22023")}
  end if;
  if not (${SERVICE_CALLER} or ${ctx.scope.can("record_template_application.tenant", apply)}) then
    ${fail("TEMPLATE_FORBIDDEN", "You may not apply templates here")}
  end if;
  select * into v_tpl from ${t} x where x.${ct("id")} = record_template_application.template_id;
  if not found or not ${visibleIn("v_tpl.", "record_template_application.tenant")} then
    ${fail("TEMPLATE_NOT_FOUND", "No such template", "P0002")}
  end if;
  if not exists (select 1 from ${ver} y where y.${cv("id")} = record_template_application.version_id
      and y.${cv("template")} = v_tpl.${ct("id")} and y.${cv("publishedAt")} is not null) then
    ${fail("TEMPLATE_NOT_PUBLISHED", "Not a published version of this template", "P0002")}
  end if;
  ${ctx.hook("before_template_apply", [
    [id, "record_template_application.tenant"],
    ["uuid", `v_tpl.${ct("id")}`],
    ["text", "record_template_application.subject_type"],
    ["text", "record_template_application.subject_id"],
  ])}
  insert into ${app} (${ca("template")}, ${ca("version")}, ${ca("tenant")}, ${ca("subjectType")}, ${ca("subjectId")}${also("applications", "appliedBy", () => `, ${ca("appliedBy")}`)})
  values (v_tpl.${ct("id")}, record_template_application.version_id, record_template_application.tenant,
    record_template_application.subject_type, record_template_application.subject_id${also("applications", "appliedBy", () => ", (select auth.uid())")})
  returning * into v_row;
  ${ctx.record({
    type: "template.applied",
    payload: `jsonb_build_object('organizationId', v_row.${ca("tenant")}, 'subjectType', v_row.${ca("subjectType")}, 'subjectId', v_row.${ca("subjectId")}, 'id', v_row.${ca("id")}, 'templateId', v_row.${ca("template")}, 'versionId', v_row.${ca("version")})`,
    subject: `'template-applications/' || v_row.${ca("id")}::text`,
    tenant: `v_row.${ca("tenant")}`,
    audit: {
      category: "data",
      targetType: "template_application",
      recordId: `v_row.${ca("id")}::text`,
      targetLabel: `v_tpl.${ct("name")}`,
    },
  })}
  ${ctx.hook("after_template_apply", [["uuid", `v_row.${ca("id")}`]])}
  return ${applicationJson("v_row")};
end;
$$;
${userGrant(`${fn("record_template_application")}(uuid, uuid, ${id}, text, text)`)}

-- The tenant's applications, newest first, of one template or onto one
-- subject when those are given.
create or replace function ${fn("template_applications_list")}(tenant ${id}, template_id uuid, subject_type text, subject_id text)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(r.value order by r.at desc, r.id), '[]'::jsonb)
  from (
    select ${applicationJson("a")} as value, a.${ca("appliedAt")} as at, a.${ca("id")} as id
    from ${app} a
    where a.${ca("tenant")} = template_applications_list.tenant
      and (template_applications_list.template_id is null or a.${ca("template")} = template_applications_list.template_id)
      and (template_applications_list.subject_type is null or a.${ca("subjectType")} = template_applications_list.subject_type)
      and (template_applications_list.subject_id is null or a.${ca("subjectId")} = template_applications_list.subject_id)
    order by a.${ca("appliedAt")} desc, a.${ca("id")}
    limit 200
  ) r
$$;
${userGrant(`${fn("template_applications_list")}(${id}, uuid, text, text)`)}
${workflows?.functions ?? ""}${recurringParts(ctx, { read, mayManage, visible: brands.visible, system })}${templateRowsSql(ctx)}`;
}

function contract(ctx: BlockSqlContext): readonly BlockSqlContractFunction[] {
  return [
    {
      name: "upsert_template",
      args: [
        "uuid",
        "{id}",
        "text",
        "text",
        "text",
        "jsonb",
        ...extraFieldsArg(ctx.extraColumns("templates", RESERVED)).contract,
      ],
      returns: "jsonb",
    },
    {
      name: "templates_list",
      args: ["{id}", "text", "text"],
      returns: "jsonb",
    },
    { name: "page_templates", args: ["{id}", "jsonb"], returns: "jsonb" },
    { name: "template_get", args: ["uuid"], returns: "jsonb" },
    { name: "templates_get_many", args: ["uuid[]"], returns: "jsonb" },
    { name: "delete_template", args: ["uuid"], returns: "boolean" },
    {
      name: "upsert_template_draft",
      args: ["uuid", "jsonb"],
      returns: "jsonb",
    },
    { name: "publish_template_version", args: ["uuid"], returns: "jsonb" },
    { name: "template_versions_list", args: ["uuid"], returns: "jsonb" },
    {
      name: "set_default_template",
      args: ["uuid", "boolean"],
      returns: "boolean",
    },
    { name: "fork_template", args: ["uuid", "{id}"], returns: "jsonb" },
    { name: "sync_templates", args: ["jsonb"], returns: "integer" },
    { name: "template_apply_target", args: ["uuid", "{id}"], returns: "jsonb" },
    {
      name: "record_template_application",
      args: ["uuid", "uuid", "{id}", "text", "text"],
      returns: "jsonb",
    },
    {
      name: "template_applications_list",
      args: ["{id}", "uuid", "text", "text"],
      returns: "jsonb",
    },
    ...(ctx.installed("workflow-editor")
      ? [
          {
            name: "attach_template_workflow",
            args: ["uuid", "uuid", "jsonb", "boolean"],
            returns: "jsonb",
          },
          {
            name: "detach_template_workflow",
            args: ["uuid", "uuid"],
            returns: "boolean",
          },
          { name: "template_workflows_list", args: ["uuid"], returns: "jsonb" },
        ]
      : []),
    ...recurringContract(ctx),
    ...(templateTypes(ctx).some((item) => item.storage === "rows")
      ? [
          {
            name: "instantiate_template",
            args: ["uuid", "{id}", "jsonb"],
            returns: "jsonb",
          },
          { name: "pack_template", args: ["uuid"], returns: "jsonb" },
          {
            name: "unpack_template",
            args: ["uuid", "uuid", "{id}"],
            returns: "uuid",
          },
        ]
      : templateTypes(ctx).length === 0
        ? []
        : [
            {
              name: "instantiate_template",
              args: ["uuid", "{id}", "jsonb"],
              returns: "jsonb",
            },
          ]),
    { name: "clone_row", args: ["regclass", "uuid", "jsonb"], returns: "uuid" },
    { name: "template_table", args: ["regclass"], returns: "void" },
  ];
}

export const TEMPLATES: BlockSqlDefinition = {
  name: "templates",
  scopes: ["tenant"],
  title: "Templates",
  description:
    "Typed, versioned templates (system starters and tenant forks) that create records, with merge fields and workflows started on each record they create.",
  requires: ["memberships", "permissions", "recurrence"],
  integrates: [
    "outbox",
    "audit",
    "workflow-editor",
    "jsonb-schemas",
    "reminders",
  ],
  internal: ["template_brand"],
  target: "schema",
  modes: ["managed", "custom"],
  version: 1,
  names: NAMES,
  contract,
  build,
};
