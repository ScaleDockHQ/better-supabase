import type { PromptsEvents } from "../../blocks/prompts/events.ts";
import type {
  BlockSqlContext,
  BlockSqlEvents,
  BlockSqlNames,
} from "../context.ts";
import type { BlockSqlDefinition } from "../module-types.ts";

import { sqlIdent } from "../../core/template.ts";
import {
  filterAny,
  filterSet,
  listBody,
  listDeclare,
  searchPattern,
} from "../list-template.ts";
import { loadRecordUnguarded } from "../record-guard.ts";
import {
  fail,
  lockTable,
  raise,
  schemaPreamble,
  serviceGrant,
} from "../shared.ts";

const VERSIONS = {
  id: "id",
  tenant: "tenant_id",
  name: "name",
  version: "version",
  template: "template",
  variables: "variables",
  config: "config",
  createdAt: "created_at",
} as const;

const LABELS = {
  tenant: "tenant_id",
  name: "name",
  label: "label",
  version: "version",
  updatedAt: "updated_at",
} as const;

const EVENTS: BlockSqlEvents<PromptsEvents> = {
  "prompt_label.changed": {
    subject: "prompts",
    payload: [
      "organizationId",
      "name",
      "label",
      "version",
      "previousVersion",
      "actorId",
    ],
  },
};

const NAMES: BlockSqlNames = {
  options: ["maxBytes"],
  events: EVENTS,
  tables: {
    versions: {
      name: "prompt_versions",
      columns: VERSIONS,
      lifecycle: { tenant: "tenant" },
      app: {},
      optional: ["createdAt", "config"],
    },
    labels: {
      name: "prompt_labels",
      columns: LABELS,
      lifecycle: { tenant: "tenant" },
      app: {},
      optional: ["updatedAt"],
    },
  },
};

function build(ctx: BlockSqlContext): string {
  const id = ctx.idType;
  const fn = (name: string): string => ctx.fn(name);

  const v = (column: keyof typeof VERSIONS): string =>
    ctx.col("versions", column);

  const l = (column: keyof typeof LABELS): string => ctx.col("labels", column);
  const versions = ctx.table("versions");
  const labels = ctx.table("labels");
  const versionsName = ctx.tableName("versions").name;
  const labelsName = ctx.tableName("labels").name;
  const maxBytes = ctx.number("maxBytes", 100 * 1024);

  if (!Number.isInteger(maxBytes) || maxBytes < 1) {
    throw new TypeError(
      "blocks.prompts.options.maxBytes must be a whole number of bytes",
    );
  }

  const hasCreated = ctx.has("versions", "createdAt");
  const hasConfig = ctx.has("versions", "config");
  const hasUpdated = ctx.has("labels", "updatedAt");

  const versionJson = (row: string): string =>
    `jsonb_build_object(${Object.entries(VERSIONS)
      .map(
        ([logical, key]) =>
          `'${key}', ${ctx.has("versions", logical) ? `${row}.${ctx.col("versions", logical)}` : "null"}`,
      )
      .join(", ")})`;

  const key = (alias: string, column: string): string =>
    `coalesce(${alias}.${column}::text, '')`;

  const nameCheck = `^[a-z0-9][a-z0-9_.:/-]{0,127}$`;
  const labelCheck = `^[a-z0-9][a-z0-9_-]{0,63}$`;

  const promptGroups = `(
    select g.${v("name")} as name,
      max(g.${v("version")}) as latest_version,
      count(*) as version_count,
      ${hasCreated ? `max(g.${v("createdAt")})` : "null::timestamptz"} as updated_at,
      coalesce((
        select jsonb_object_agg(y.${l("label")}, y.${l("version")}) from ${labels} y
        where ${key("y", l("tenant"))} = coalesce(page_prompts.tenant::text, '') and y.${l("name")} = g.${v("name")}
      ), '{}'::jsonb) as labels
    from ${versions} g
    where ${key("g", v("tenant"))} = coalesce(page_prompts.tenant::text, '')
    group by g.${v("name")}
  )`;

  const promptName = { expr: "x.name", dir: "asc", type: "text" } as const;

  const promptPage = {
    name: "page_prompts",
    from: promptGroups,
    alias: "x",
    where: [
      filterAny("name", "x.name"),
      `(not ${filterSet("label")} or x.labels ?| (case when jsonb_typeof(v_filters -> 'label') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'label')) else array[v_filters ->> 'label'] end))`,
      "(v_search is null or x.name ilike v_search)",
    ],
    keys: [promptName],
    sorts: {
      name: [promptName],
      updatedAt: [
        {
          expr: "coalesce(x.updated_at, 'epoch'::timestamptz)",
          dir: "desc",
          type: "timestamptz",
        },
        promptName,
      ],
      versionCount: [
        { expr: "x.version_count", dir: "desc", type: "bigint" },
        promptName,
      ],
    },
    rowJson: `jsonb_build_object('name', x.name, 'tenant_id', page_prompts.tenant, 'latest_version', x.latest_version, 'version_count', x.version_count, 'updated_at', x.updated_at, 'labels', x.labels)`,
    defaultLimit: 50,
    maxLimit: 200,
    invalid: (message: string) => fail("PROMPT_INVALID", message, "22023"),
  } as const;

  // The label moved from v_previous to the version in v_label_version; actor is
  // the user the service role acts for, or null.
  const labelChanged = (fnName: string): string =>
    ctx.record({
      type: "prompt_label.changed",
      payload: `jsonb_build_object('organizationId', ${fnName}.tenant::text, 'name', ${fnName}.name, 'label', ${fnName}.label, 'version', v_label_version, 'previousVersion', v_previous, 'actorId', ${fnName}.actor::text)`,
      subject: `'prompts/' || ${fnName}.name`,
      tenant: `${fnName}.tenant`,
      audit: {
        category: "configuration",
        targetType: "prompt_label",
        recordId: `${fnName}.name || ':' || ${fnName}.label`,
        targetLabel: `${fnName}.name || '@' || ${fnName}.label`,
        actor: `coalesce(${fnName}.actor, auth.uid())`,
      },
    });

  const moveLabel = (
    fnName: string,
    versionExpr: string,
  ): string => `select y.${l("version")} into v_previous from ${labels} y
  where ${key("y", l("tenant"))} = coalesce(${fnName}.tenant::text, '') and y.${l("name")} = ${fnName}.name and y.${l("label")} = ${fnName}.label
  for update;
  v_label_version := ${versionExpr};
  insert into ${labels} (${l("tenant")}, ${l("name")}, ${l("label")}, ${l("version")})
  values (${fnName}.tenant, ${fnName}.name, ${fnName}.label, v_label_version)
  on conflict ((coalesce(${l("tenant")}::text, '')), ${l("name")}, ${l("label")}) do update set
    ${l("version")} = excluded.${l("version")}${hasUpdated ? `,\n    ${l("updatedAt")} = now()` : ""};
  if v_previous is distinct from v_label_version then
    ${labelChanged(fnName).replaceAll("\n", "\n    ")}
  end if;`;

  return `${schemaPreamble(ctx)}
-- Prompt templates the application versions by name, per tenant or for the
-- whole system (tenant is null). A version never changes once saved; a label
-- such as production points at one version. Templates can hold instructions
-- and secrets, so only the service role reads and writes them.
create table if not exists ${versions} (
  ${v("id")} uuid primary key default gen_random_uuid(),
  ${v("tenant")} ${id},
  ${v("name")} text not null check (${v("name")} ~ '${nameCheck}'),
  ${v("version")} integer not null check (${v("version")} >= 1),
  ${v("template")} text not null check (length(${v("template")}) between 1 and ${maxBytes}),
  ${v("variables")} jsonb not null default '[]'::jsonb check (jsonb_typeof(${v("variables")}) = 'array')${hasConfig ? `,\n  ${v("config")} jsonb not null default '{}'::jsonb check (jsonb_typeof(${v("config")}) = 'object')` : ""}${hasCreated ? `,\n  ${v("createdAt")} timestamptz not null default now()` : ""}
);
create unique index if not exists ${sqlIdent(`bsb_${versionsName}_key`)} on ${versions} ((coalesce(${v("tenant")}::text, '')), ${v("name")}, ${v("version")});
create index if not exists ${sqlIdent(`${versionsName}_tenant_idx`)} on ${versions} (${v("tenant")});
${lockTable(versions)}

create table if not exists ${labels} (
  ${l("tenant")} ${id},
  ${l("name")} text not null,
  ${l("label")} text not null check (${l("label")} ~ '${labelCheck}'),
  ${l("version")} integer not null check (${l("version")} >= 1)${hasUpdated ? `,\n  ${l("updatedAt")} timestamptz not null default now()` : ""}
);
create unique index if not exists ${sqlIdent(`bsb_${labelsName}_key`)} on ${labels} ((coalesce(${l("tenant")}::text, '')), ${l("name")}, ${l("label")});
create index if not exists ${sqlIdent(`${labelsName}_tenant_idx`)} on ${labels} (${l("tenant")});
${lockTable(labels)}

-- Creates template as the next version of name and returns it. config holds
-- the model and sampling settings the version was written for. A label moves
-- to the new version in the same call; actor is the user the call acts for and
-- goes on the prompt_label.changed event.
drop function if exists ${fn("create_prompt_version")}(text, text, ${id}, jsonb, text);
create or replace function ${fn("create_prompt_version")}(name text, template text, tenant ${id} default null, variables jsonb default '[]'::jsonb, label text default null, config jsonb default null, actor uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row ${versions}%rowtype;
  v_next integer;
  v_previous integer;
  v_label_version integer;
begin
  if create_prompt_version.config is not null and jsonb_typeof(create_prompt_version.config) <> 'object' then
    ${raise("config must be a JSON object", "22023", "PROMPT_INVALID")}
  end if;
  perform pg_advisory_xact_lock(hashtextextended(coalesce(create_prompt_version.tenant::text, '') || ':' || create_prompt_version.name, 0));
  select coalesce(max(x.${v("version")}), 0) + 1 into v_next from ${versions} x
  where ${key("x", v("tenant"))} = coalesce(create_prompt_version.tenant::text, '') and x.${v("name")} = create_prompt_version.name;
  insert into ${versions} (${v("tenant")}, ${v("name")}, ${v("version")}, ${v("template")}, ${v("variables")}${hasConfig ? `, ${v("config")}` : ""})
  values (create_prompt_version.tenant, create_prompt_version.name, v_next, create_prompt_version.template, coalesce(create_prompt_version.variables, '[]'::jsonb)${hasConfig ? ", coalesce(create_prompt_version.config, '{}'::jsonb)" : ""})
  returning * into v_row;
  if create_prompt_version.label is not null then
    ${moveLabel("create_prompt_version", "v_next").replaceAll("\n", "\n    ")}
  end if;
  return ${versionJson("v_row")};
end;
$$;
${serviceGrant(`${fn("create_prompt_version")}(text, text, ${id}, jsonb, text, jsonb, uuid)`)}

-- The version of name that label (default production) points at, or the
-- exact version when one is given. A tenant's own prompt wins over the
-- system prompt of the same name. Null when there is none.
create or replace function ${fn("get_prompt")}(name text, label text default 'production', version integer default null, tenant ${id} default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row ${versions}%rowtype;
begin
  ${loadRecordUnguarded(
    `select x.* into v_row from ${versions} x
  where x.${v("name")} = get_prompt.name
    and (x.${v("tenant")} is null or x.${v("tenant")} = get_prompt.tenant)
    and (
      (get_prompt.version is not null and x.${v("version")} = get_prompt.version)
      or (get_prompt.version is null and exists (
        select 1 from ${labels} y
        where ${key("y", l("tenant"))} = ${key("x", v("tenant"))}
          and y.${l("name")} = x.${v("name")}
          and y.${l("label")} = get_prompt.label
          and y.${l("version")} = x.${v("version")}
      ))
    )
  order by (x.${v("tenant")} is null), x.${v("version")} desc
  limit 1;`,
    "return null;",
    "service caller",
  )}
  return ${versionJson("v_row")};
end;
$$;
${serviceGrant(`${fn("get_prompt")}(text, text, integer, ${id})`)}

-- Points label at an existing version of name and returns the version. When
-- the label moves, it records prompt_label.changed with the previous version
-- and actor, the user the call acts for.
drop function if exists ${fn("set_prompt_label")}(text, text, integer, ${id});
create or replace function ${fn("set_prompt_label")}(name text, label text, version integer, tenant ${id} default null, actor uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row ${versions}%rowtype;
  v_previous integer;
  v_label_version integer;
begin
  ${loadRecordUnguarded(
    `select x.* into v_row from ${versions} x
  where x.${v("name")} = set_prompt_label.name
    and x.${v("version")} = set_prompt_label.version
    and ${key("x", v("tenant"))} = coalesce(set_prompt_label.tenant::text, '');`,
    raise(
      "No version % of prompt %",
      "P0002",
      "PROMPT_NOT_FOUND",
      "set_prompt_label.version, set_prompt_label.name",
    ),
    "service caller",
  )}
  ${moveLabel("set_prompt_label", "set_prompt_label.version")}
  return ${versionJson("v_row")};
end;
$$;
${serviceGrant(`${fn("set_prompt_label")}(text, text, integer, ${id}, uuid)`)}

-- Every version of name for a tenant (or the system when tenant is null),
-- newest first, each with the labels that point at it.
create or replace function ${fn("list_prompt_versions")}(name text, tenant ${id} default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  return (
    select coalesce(jsonb_agg(${versionJson("x")} || jsonb_build_object('labels', coalesce((
      select jsonb_agg(y.${l("label")} order by y.${l("label")}) from ${labels} y
      where ${key("y", l("tenant"))} = ${key("x", v("tenant"))}
        and y.${l("name")} = x.${v("name")} and y.${l("version")} = x.${v("version")}
    ), '[]'::jsonb)) order by x.${v("version")} desc), '[]'::jsonb)
    from ${versions} x
    where x.${v("name")} = list_prompt_versions.name
      and ${key("x", v("tenant"))} = coalesce(list_prompt_versions.tenant::text, '')
  );
end;
$$;
${serviceGrant(`${fn("list_prompt_versions")}(text, ${id})`)}

-- One page of the prompt names a tenant (or the system when tenant is null)
-- has saved, in name order. Each item has the latest version, how many
-- versions exist, the labels with the version each points at, and when the
-- latest version was saved. after is the last name of the previous page. It
-- runs as invoker: only the service role may call it and it reads no template.
create or replace function ${fn("list_prompts")}(tenant ${id} default null, after text default null, max_rows integer default 50)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_size integer := least(greatest(coalesce(list_prompts.max_rows, 50), 1), 200);
  v_items jsonb;
  v_more boolean;
begin
  select coalesce(jsonb_agg(n.item order by n.name), '[]'::jsonb) into v_items
  from (
    select x.${v("name")} as name, jsonb_build_object(
      'name', x.${v("name")},
      'tenant_id', list_prompts.tenant,
      'latest_version', max(x.${v("version")}),
      'version_count', count(*),
      'updated_at', ${hasCreated ? `max(x.${v("createdAt")})` : "null"},
      'labels', coalesce((
        select jsonb_object_agg(y.${l("label")}, y.${l("version")}) from ${labels} y
        where ${key("y", l("tenant"))} = coalesce(list_prompts.tenant::text, '') and y.${l("name")} = x.${v("name")}
      ), '{}'::jsonb)
    ) as item
    from ${versions} x
    where ${key("x", v("tenant"))} = coalesce(list_prompts.tenant::text, '')
      and (list_prompts.after is null or x.${v("name")} > list_prompts.after)
    group by x.${v("name")}
    order by x.${v("name")}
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
${serviceGrant(`${fn("list_prompts")}(${id}, text, integer)`)}

-- The prompt names of a tenant (the system when tenant is null) as a keyset
-- page (ADR 1077), with the same items as list_prompts. filters is { name,
-- label (each a value or a list), search (name), sort (name, updatedAt,
-- versionCount), direction, count, limit, after, paged, total,
-- totalCap }. Service role only, and it reads no template.
create or replace function ${fn("page_prompts")}(tenant ${id} default null, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_prompts.filters, '{}'::jsonb);
  v_search text := ${searchPattern()};
  ${listDeclare(promptPage)}
begin
  ${listBody(promptPage)}
end;
$$;
${serviceGrant(`${fn("page_prompts")}(${id}, jsonb)`)}`;
}

export const PROMPTS: BlockSqlDefinition = {
  name: "prompts",
  title: "Prompts",
  description:
    "Versioned prompt templates by name, per tenant or for the whole system, with labels such as production that point at one version; only the service role reads and writes them.",
  requires: [],
  integrates: ["outbox", "audit"],
  target: "schema",
  version: 2,
  names: NAMES,
  upgrades: [
    {
      from: 1,
      description:
        "prompt_versions gains config (jsonb, default {}): the model and sampling settings a version was written for. create_prompt_version takes config and actor, set_prompt_label takes actor, and a label that moves records prompt_label.changed with the previous version and the actor.",
      sql: (ctx) =>
        ctx.has("versions", "config")
          ? `alter table ${ctx.table("versions")} add column if not exists ${ctx.col("versions", "config")} jsonb not null default '{}'::jsonb check (jsonb_typeof(${ctx.col("versions", "config")}) = 'object');`
          : "",
    },
  ],
  build,
};
