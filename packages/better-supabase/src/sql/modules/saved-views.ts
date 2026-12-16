import type { SavedViewsEvents } from "../../blocks/saved-views/events.ts";
import type {
  BlockSqlContext,
  BlockSqlContractFunction,
  BlockSqlEvents,
  BlockSqlNames,
} from "../context.ts";
import type { BlockSqlDefinition, BlockSqlLayout } from "../module-types.ts";

import { sqlIdent } from "../../core/template.ts";
import { createdOrUpdated } from "../event-verbs.ts";
import {
  filterAny,
  listBody,
  listDeclare,
  searchPattern,
} from "../list-template.ts";
import { policy as makePolicy, renderPolicy } from "../policy.ts";
import { RANK_KEY_PATTERN, rankAfter } from "../rank-sql.ts";
import { declareRead } from "../reads.ts";
import { loadRecordUnguarded } from "../record-guard.ts";
import {
  columnsObject,
  extraFieldsArg,
  extraFieldsJson,
  fail,
  insertExtraColumns,
  lockTable,
  schemaPreamble,
  userGrant,
  writeExtraColumns,
} from "../shared.ts";
import { OPERATIONS } from "./permissions-model.ts";
import { publishContract, publishParts } from "./saved-views-publish.ts";
import { callerTeamIdsSql } from "./team-ids.ts";

/** The layouts a saved view can open in. */
export const SAVED_VIEW_KINDS = [
  "table",
  "board",
  "calendar",
  "timeline",
  "gantt",
] as const;

/** Who sees a saved view: its owner, a team, or the whole tenant. */
export const SAVED_VIEW_SCOPES = ["user", "team", "tenant"] as const;

const MAX_STATE_BYTES = 65_536;

const EVENTS: BlockSqlEvents<SavedViewsEvents> = {
  "saved_view.created": {
    subject: "saved-views",
    payload: ["organizationId", "id", "kind", "name"],
  },
  "saved_view.updated": {
    subject: "saved-views",
    payload: ["organizationId", "id", "kind", "name"],
  },
  "saved_view.deleted": {
    subject: "saved-views",
    payload: ["organizationId", "id"],
  },
  "saved_view.published": {
    subject: "saved-views",
    payload: ["organizationId", "id", "toolName", "version"],
  },
  "saved_view.unpublished": {
    subject: "saved-views",
    payload: ["organizationId", "id", "toolName", "version"],
  },
  "saved_view.queried": {
    subject: "saved-views",
    payload: ["organizationId", "id", "toolName", "version", "rows", "channel"],
  },
};

const NAMES: BlockSqlNames = {
  entities: {
    saved_view: { table: "views", singular: "saved_view", primary: true },
  },
  events: EVENTS,
  reads: [
    declareRead(
      "list",
      "list_views",
      {
        tenant: { param: "tenant", type: "id" },
        list: { param: "list", type: "text" },
      },
      [
        {
          id: "text",
          list: "text",
          scope: "text",
          ownerId: "text?",
          teamId: "text?",
          name: "text",
          kind: "text",
          state: "json",
          rank: "text",
          isDefault: "bool",
          updatedAt: "text",
        },
      ],
      "The saved views of one list the caller can see, in rank order.",
      ["saved_views"],
    ),
  ],
  hooks: ["before_view_save", "after_view_save"],
  options: [],
  tables: {
    views: {
      name: "saved_views",
      app: {},
      lifecycle: { tenant: "tenant", export: true },
      columns: {
        id: "id",
        tenant: "tenant_id",
        list: "list",
        scope: "scope",
        owner: "owner_id",
        team: "team_id",
        name: "name",
        kind: "kind",
        state: "state",
        rank: "rank",
        isDefault: "is_default",
        createdAt: "created_at",
        updatedAt: "updated_at",
        published: "published",
        toolName: "tool_name",
        publishedVersion: "published_version",
        publishedColumns: "published_columns",
        publishedRowCap: "published_row_cap",
        publishedDescription: "published_description",
        publishedAt: "published_at",
      },
    },
    preferences: {
      name: "saved_view_preferences",
      app: {},
      lifecycle: { user: "user", tenant: "tenant" },
      optionalTable: true,
      columns: {
        view: "view_id",
        user: "user_id",
        tenant: "tenant_id",
        isDefault: "is_default",
        hidden: "hidden",
        pinned: "pinned",
        updatedAt: "updated_at",
      },
    },
  },
};

const textList = (values: readonly string[]): string =>
  values.map((value) => `'${value}'`).join(", ");

/**
 * The columns your schema files add, added to a managed views table. The
 * preference keys `list_views` returns next to them are reserved.
 */
const extrasOf = (ctx: BlockSqlContext) =>
  ctx.extraColumns("views", ["ownerId", "teamId", "updatedAt", "preferences"]);

function build(ctx: BlockSqlContext, layout: BlockSqlLayout): string {
  if (ctx.mode === "custom") {
    return "";
  }

  const extras = extrasOf(ctx);
  const views = ctx.table("views");
  const required = insertExtraColumns(views, extras, "upsert_view.fields");
  const c = (column: string): string => ctx.col("views", column);

  const [id, tenant, list, scope, owner, team, name, kind, state, rank] = [
    c("id"),
    c("tenant"),
    c("list"),
    c("scope"),
    c("owner"),
    c("team"),
    c("name"),
    c("kind"),
    c("state"),
    c("rank"),
  ];

  const isDefault = c("isDefault");
  const createdAt = c("createdAt");
  const updatedAt = c("updatedAt");
  const read = ctx.permission("read", OPERATIONS["saved-views.read"]);
  const share = ctx.permission("share", OPERATIONS["saved-views.share"]);

  const publishKey = ctx.permission(
    "publish",
    OPERATIONS["saved-views.publish"],
  );

  const teams = callerTeamIdsSql(ctx, layout);

  const inTeam = (value: string): string =>
    teams === "" ? "false" : `${value} in (${teams})`;

  const slot = `coalesce(case ${scope} when 'user' then ${owner}::text when 'team' then ${team} end, '')`;

  const index = (suffix: string): string =>
    sqlIdent(`${ctx.tableName("views").name}_${suffix}_idx`);

  const fn = (value: string): string => ctx.fn(value);

  // A user sees their own views, their teams' views and the tenant's views.
  const visible = `${tenant} in (select ${ctx.scope.ids(read)})
  and (
    (${scope} = 'user' and ${owner} = (select auth.uid()))
    or (${scope} = 'team' and ${inTeam(team)})
    or ${scope} = 'tenant'
  )`;

  const mayEdit = (alias: string): string =>
    `(auth.role() = 'service_role'
    or (${alias}.${scope} = 'user' and coalesce(${alias}.${owner} = auth.uid(), false))
    or (${alias}.${scope} <> 'user' and ${ctx.scope.can(`${alias}.${tenant}`, share)}))`;

  // `visible` for a row a security definer function has read.
  const maySee = (alias: string): string =>
    `(auth.role() = 'service_role'
    or (${ctx.scope.can(`${alias}.${tenant}`, read)} and (
      (${alias}.${scope} = 'user' and coalesce(${alias}.${owner} = auth.uid(), false))
      or (${alias}.${scope} = 'team' and ${inTeam(`${alias}.${team}`)})
      or ${alias}.${scope} = 'tenant')))`;

  const publishing = publishParts(ctx, { views, maySee, publish: publishKey });

  const tables = ctx.manages
    ? `create table if not exists ${views} (
  ${id} uuid primary key default gen_random_uuid(),
  ${tenant} ${ctx.idType} not null,
  ${list} text not null check (length(${list}) between 1 and 80),
  ${scope} text not null default 'user' check (${scope} in (${textList(SAVED_VIEW_SCOPES)})),
  ${owner} uuid references auth.users (id) on delete cascade,
  ${team} text,
  ${name} text not null check (length(${name}) between 1 and 120),
  ${kind} text not null default 'table' check (${kind} in (${textList(SAVED_VIEW_KINDS)})),
  ${state} jsonb not null default '{}'::jsonb check (jsonb_typeof(${state}) = 'object' and pg_column_size(${state}) <= ${String(MAX_STATE_BYTES)}),
  ${rank} text collate "C" not null default 'V',
  ${isDefault} boolean not null default false,
  ${createdAt} timestamptz not null default now(),
  ${updatedAt} timestamptz not null default now()${publishing?.create ?? ""},
  check (${scope} <> 'user' or ${owner} is not null),
  check (${scope} <> 'team' or ${team} is not null)
);
create index if not exists ${index("list")} on ${views} (${tenant}, ${list});
create index if not exists ${index("owner")} on ${views} (${owner}) where ${owner} is not null;
create unique index if not exists ${index("default")} on ${views} (${tenant}, ${list}, ${scope}, (${slot})) where ${isDefault};${publishing === undefined ? "" : `\n${publishing.index}`}
${lockTable(views, { read: true })}
`
    : "";

  const collection = ctx.installed("collections")
    ? collectionCheck(ctx.of("collections"))
    : "";

  const preferences = ctx.hasTable("preferences")
    ? preferenceParts(ctx, { views, maySee })
    : undefined;

  const viewSource =
    preferences === undefined
      ? views
      : `(select v.*, ${preferences.value} as bsb_preference from ${views} v${preferences.join})`;

  const viewJson = (row: string): string =>
    `jsonb_build_object(
    'id', ${row}.${id},
    'list', ${row}.${list},
    'scope', ${row}.${scope},
    'ownerId', ${row}.${owner},
    'teamId', ${row}.${team},
    'name', ${row}.${name},
    'kind', ${row}.${kind},
    'state', ${row}.${state},
    'rank', ${row}.${rank},
    'isDefault', ${row}.${isDefault},
    'updatedAt', ${row}.${updatedAt}${extraFieldsJson(row, extras)}${preferences === undefined ? "" : `,\n    'preference', ${row}.bsb_preference`}
  )`;

  const viewId = { expr: `x.${id}`, dir: "asc", type: "uuid" } as const;

  const rankKeys = [
    { expr: `x.${rank} collate "C"`, dir: "asc", type: "text" },
    viewId,
  ] as const;

  const nameKeys = [
    { expr: `lower(x.${name})`, dir: "asc", type: "text" },
    viewId,
  ] as const;

  const viewPage = {
    name: "page_saved_views",
    from: viewSource,
    alias: "x",
    where: [
      `x.${tenant} = page_saved_views.tenant`,
      filterAny("list", `x.${list}`),
      filterAny("scope", `x.${scope}`),
      filterAny("kind", `x.${kind}`),
      `(v_search is null or x.${name} ilike v_search)`,
    ],
    keys: rankKeys,
    sorts: {
      rank: rankKeys,
      name: nameKeys,
      updatedAt: [
        { expr: `x.${updatedAt}`, dir: "desc", type: "timestamptz" },
        viewId,
      ],
    },
    facets: { scope: `x.${scope}`, kind: `x.${kind}` },
    rowJson: viewJson("x"),
    defaultLimit: 50,
    maxLimit: 200,
    invalid: (message: string) => fail("SAVED_VIEW_INVALID", message, "22023"),
  } as const;

  return `${schemaPreamble(ctx)}
${tables}
${renderPolicy(makePolicy({ table: views, name: ctx.naming.rename("saved_views_read"), command: "select", roles: ["authenticated"], using: visible }), { target: views })}
${preferences?.ddl ?? ""}

${extraFieldsArg(extras).drop(fn("upsert_view"), `${ctx.idType}, text, text, text, text, text, jsonb, uuid`)}
create or replace function ${fn("upsert_view")}(tenant ${ctx.idType}, list text, name text, kind text, scope text, team text, state jsonb, view_id uuid${extraFieldsArg(extras).param})
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_id uuid := upsert_view.view_id;
  v_inserted boolean := upsert_view.view_id is null;
  v_row ${views};
  v_last text;
  v_rank text;
  v_service boolean := auth.role() = 'service_role';
begin
  if upsert_view.scope is null or upsert_view.scope not in (${textList(SAVED_VIEW_SCOPES)}) then
    ${fail("SAVED_VIEW_INVALID", "scope must be user, team or tenant", "22023")}
  end if;
  if upsert_view.kind is null or upsert_view.kind not in (${textList(SAVED_VIEW_KINDS)}) then
    ${fail("SAVED_VIEW_INVALID", "unknown view kind", "22023")}
  end if;
  if upsert_view.state is null or jsonb_typeof(upsert_view.state) <> 'object' then
    ${fail("SAVED_VIEW_INVALID", "state must be an object", "22023")}
  end if;
  if not (v_service or ${ctx.scope.can("upsert_view.tenant", read)}) then
    ${fail("SAVED_VIEW_FORBIDDEN", "not allowed to save views")}
  end if;${collection}
  if upsert_view.scope = 'user' and auth.uid() is null then
    ${fail("SAVED_VIEW_INVALID", "a personal view needs a signed-in user", "22023")}
  end if;
  if upsert_view.scope <> 'user' and not (v_service or ${ctx.scope.can("upsert_view.tenant", share)}) then
    ${fail("SAVED_VIEW_FORBIDDEN", "not allowed to share views")}
  end if;
  if upsert_view.scope = 'team' then
    if upsert_view.team is null then
      ${fail("SAVED_VIEW_INVALID", "a team view needs a team", "22023")}
    end if;
    if not (v_service or ${inTeam("upsert_view.team")}) then
      ${fail("SAVED_VIEW_FORBIDDEN", "not a member of this team")}
    end if;
  end if;
  if v_id is not null then
    ${loadRecordUnguarded(`select * into v_row from ${views} where ${id} = v_id and ${tenant} = upsert_view.tenant for update;`, fail("SAVED_VIEW_NOT_FOUND", "saved view not found", "P0002"), "organization argument", 4)}
    if not ${mayEdit("v_row")} then
      ${fail("SAVED_VIEW_FORBIDDEN", "not allowed to change this view")}
    end if;${publishing?.guard ?? ""}
  end if;
  ${ctx.hook("before_view_save", [
    [ctx.idType, "upsert_view.tenant"],
    ["text", "upsert_view.list"],
    ["text", "upsert_view.scope"],
    ["jsonb", "upsert_view.state"],
  ])}
  if v_id is null then
    select max(v.${rank} collate "C") into v_last from ${views} v
      where v.${tenant} = upsert_view.tenant and v.${list} = upsert_view.list;
    v_rank := ${rankAfter("v_last")};
    insert into ${views} (${tenant}, ${list}, ${scope}, ${owner}, ${team}, ${name}, ${kind}, ${state}, ${rank}${required.columns})
    values (upsert_view.tenant, upsert_view.list, upsert_view.scope, auth.uid(),
      case when upsert_view.scope = 'team' then upsert_view.team end,
      upsert_view.name, upsert_view.kind, upsert_view.state, v_rank${required.values})
    returning ${id} into v_id;
  else
    update ${views} set
      ${list} = upsert_view.list,
      ${scope} = upsert_view.scope,
      ${team} = case when upsert_view.scope = 'team' then upsert_view.team end,
      ${owner} = coalesce(${owner}, auth.uid()),
      ${name} = upsert_view.name,
      ${kind} = upsert_view.kind,
      ${state} = upsert_view.state,
      -- The default is per list, scope and team; moving the view drops it.
      ${isDefault} = case
        when ${scope} = upsert_view.scope and ${list} = upsert_view.list
          and ${team} is not distinct from case when upsert_view.scope = 'team' then upsert_view.team end
        then ${isDefault} else false end,
      ${updatedAt} = now()
    where ${id} = v_id
    returning ${rank} into v_rank;
  end if;${writeExtraColumns(views, extras, "upsert_view.fields", `x.${id} = v_id`)}
  ${createdOrUpdated("v_inserted", (verb) =>
    ctx.record({
      type: `saved_view.${verb}`,
      payload: `jsonb_build_object('organizationId', upsert_view.tenant, 'id', v_id, 'kind', upsert_view.kind, 'name', upsert_view.name)`,
      subject: `'saved-views/' || v_id::text`,
      tenant: "upsert_view.tenant",
      audit: false,
    }),
  )}
  ${ctx.hook("after_view_save", [["uuid", "v_id"]])}
  return jsonb_build_object('id', v_id, 'rank', v_rank${
    extras.length === 0
      ? ""
      : `, 'fields', (select ${columnsObject(
          "v",
          extras.map((extra) => extra.name),
        )} from ${views} v where v.${id} = v_id)`
  });
end;
$$;
${userGrant(`${fn("upsert_view")}(${ctx.idType}, text, text, text, text, text, jsonb, uuid${extraFieldsArg(extras).type})`)}

create or replace function ${fn("list_views")}(tenant ${ctx.idType}, list text)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object(
    'id', v.${id},
    'list', v.${list},
    'scope', v.${scope},
    'ownerId', v.${owner},
    'teamId', v.${team},
    'name', v.${name},
    'kind', v.${kind},
    'state', v.${state},
    'rank', v.${rank},
    'isDefault', v.${isDefault},
    'updatedAt', v.${updatedAt}${extraFieldsJson("v", extras)}${preferences?.json ?? ""}
  ) order by v.${rank} collate "C", v.${id}), '[]'::jsonb)
  from ${views} v${preferences?.join ?? ""}
  where v.${tenant} = list_views.tenant and v.${list} = list_views.list
$$;
${userGrant(`${fn("list_views")}(${ctx.idType}, text)`)}

-- The views the caller sees as a keyset page, in rank order (ADR 1077). It
-- runs as invoker, so the read policy decides which views are visible.
-- filters is { list, scope, kind (each a value or a list), search (name),
-- sort (rank, name, updatedAt), direction, facet, count, limit, after,
-- paged, total, totalCap }.
create or replace function ${fn("page_saved_views")}(tenant ${ctx.idType}, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_saved_views.filters, '{}'::jsonb);
  v_search text := ${searchPattern()};
  ${listDeclare(viewPage)}
begin
  ${listBody(viewPage)}
end;
$$;
${userGrant(`${fn("page_saved_views")}(${ctx.idType}, jsonb)`)}

-- One view the caller sees, or null. It runs as invoker.
create or replace function ${fn("get_view")}(view_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select ${viewJson("x")}
  from ${viewSource} x
  where x.${id} = get_view.view_id
$$;
${userGrant(`${fn("get_view")}(uuid)`)}

create or replace function ${fn("rank_view")}(view_id uuid, rank text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row ${views};
begin
  if rank_view.rank is null or rank_view.rank !~ ${RANK_KEY_PATTERN} then
    ${fail("SAVED_VIEW_RANK_INVALID", "not a rank key", "22023")}
  end if;
  select * into v_row from ${views} where ${id} = rank_view.view_id;
  if not found or not ${maySee("v_row")} then
    ${fail("SAVED_VIEW_NOT_FOUND", "saved view not found", "P0002")}
  end if;
  if not ${mayEdit("v_row")} then
    ${fail("SAVED_VIEW_FORBIDDEN", "not allowed to change this view")}
  end if;
  update ${views} set ${rank} = rank_view.rank, ${updatedAt} = now() where ${id} = rank_view.view_id;
  return true;
end;
$$;
${userGrant(`${fn("rank_view")}(uuid, text)`)}

-- One default per list and slot: a user's own, a team's, or the tenant's.
create or replace function ${fn("set_default_view")}(view_id uuid, on_default boolean)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row ${views};
begin
  select * into v_row from ${views} where ${id} = set_default_view.view_id for update;
  if not found or not ${maySee("v_row")} then
    ${fail("SAVED_VIEW_NOT_FOUND", "saved view not found", "P0002")}
  end if;
  if not ${mayEdit("v_row")} then
    ${fail("SAVED_VIEW_FORBIDDEN", "not allowed to change this view")}
  end if;
  if set_default_view.on_default then
    update ${views} v set ${isDefault} = false
    where v.${tenant} = v_row.${tenant} and v.${list} = v_row.${list}
      and v.${scope} = v_row.${scope} and v.${isDefault} and v.${id} <> v_row.${id}
      and coalesce(case v.${scope} when 'user' then v.${owner}::text when 'team' then v.${team} end, '')
        = coalesce(case v_row.${scope} when 'user' then v_row.${owner}::text when 'team' then v_row.${team} end, '');
  end if;
  update ${views} set ${isDefault} = coalesce(set_default_view.on_default, false), ${updatedAt} = now()
  where ${id} = set_default_view.view_id;
  return true;
end;
$$;
${userGrant(`${fn("set_default_view")}(uuid, boolean)`)}

create or replace function ${fn("delete_view")}(view_id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row ${views};
begin
  select * into v_row from ${views} where ${id} = delete_view.view_id;
  if not found or not ${maySee("v_row")} then
    ${fail("SAVED_VIEW_NOT_FOUND", "saved view not found", "P0002")}
  end if;
  if not ${mayEdit("v_row")} then
    ${fail("SAVED_VIEW_FORBIDDEN", "not allowed to change this view")}
  end if;
  delete from ${views} where ${id} = delete_view.view_id;
  ${ctx.record({
    type: "saved_view.deleted",
    payload: `jsonb_build_object('organizationId', v_row.${tenant}, 'id', delete_view.view_id)`,
    subject: `'saved-views/' || delete_view.view_id::text`,
    tenant: `v_row.${tenant}`,
    audit: false,
  })}
  return true;
end;
$$;
${userGrant(`${fn("delete_view")}(uuid)`)}

-- A copy of a view the caller sees, saved through upsert_view, so the copy
-- needs the same rights as a new view of that scope.
create or replace function ${fn("duplicate_view")}(view_id uuid, scope text, name text, team text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row ${views};
begin
  select * into v_row from ${views} where ${id} = duplicate_view.view_id;
  if not found or not ${maySee("v_row")} then
    ${fail("SAVED_VIEW_NOT_FOUND", "saved view not found", "P0002")}
  end if;
  return ${fn("upsert_view")}(v_row.${tenant}, v_row.${list},
    coalesce(duplicate_view.name, v_row.${name}), v_row.${kind},
    coalesce(duplicate_view.scope, 'user'), duplicate_view.team, v_row.${state}, null${
      extras.length === 0
        ? ""
        : `, ${columnsObject(
            "v_row",
            extras.map((extra) => extra.name),
          )}`
    });
end;
$$;
${userGrant(`${fn("duplicate_view")}(uuid, text, text, text)`)}
${preferences?.functions ?? ""}${publishing?.functions ?? ""}`;
}

/**
 * With the collections module, a view's `state.collectionId` must name a
 * collection in the same tenant that is shared or the caller's own.
 */
function collectionCheck(collections: BlockSqlContext): string {
  const c = (column: string): string => collections.col("collections", column);

  return `
  if upsert_view.state ? 'collectionId' and (
    jsonb_typeof(upsert_view.state -> 'collectionId') <> 'string'
    or (upsert_view.state ->> 'collectionId') !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
    or not exists (
      select 1 from ${collections.table("collections")} c
      where c.${c("id")} = (upsert_view.state ->> 'collectionId')::uuid
        and c.${c("tenant")} = upsert_view.tenant
        and (v_service or c.${c("scope")} <> 'user' or c.${c("owner")} = auth.uid())
    )) then
    ${fail("SAVED_VIEW_COLLECTION_NOT_FOUND", "the view's collection is not found", "P0002")}
  end if;`;
}

interface PreferenceParts {
  /** The table, its policy. */
  readonly ddl: string;
  /** `set_view_preference`. */
  readonly functions: string;
  /** The caller's preference row, joined to `v` in `list_views`. */
  readonly join: string;
  /** The `preference` key of a `list_views` row. */
  readonly json: string;
  /** The preference object of the joined row `p`, as a jsonb expression. */
  readonly value: string;
}

function preferenceParts(
  ctx: BlockSqlContext,
  shared: {
    readonly views: string;
    readonly maySee: (alias: string) => string;
  },
): PreferenceParts {
  const prefs = ctx.table("preferences");
  const p = (column: string): string => ctx.col("preferences", column);
  const v = (column: string): string => ctx.col("views", column);

  const [view, user, tenant, isDefault, hidden, pinned, updatedAt] = [
    p("view"),
    p("user"),
    p("tenant"),
    p("isDefault"),
    p("hidden"),
    p("pinned"),
    p("updatedAt"),
  ];

  const table = ctx.manages
    ? `create table if not exists ${prefs} (
  ${view} uuid not null references ${shared.views} (${v("id")}) on delete cascade,
  ${user} uuid not null references auth.users (id) on delete cascade,
  ${tenant} ${ctx.idType} not null,
  ${isDefault} boolean not null default false,
  ${hidden} boolean not null default false,
  ${pinned} boolean not null default false,
  ${updatedAt} timestamptz not null default now(),
  primary key (${view}, ${user})
);
create index if not exists ${sqlIdent(`${ctx.tableName("preferences").name}_user_idx`)} on ${prefs} (${user}, ${tenant});
${lockTable(prefs, { read: true })}
`
    : "";

  const fn = ctx.fn("set_view_preference");

  const json = (alias: string): string =>
    `jsonb_build_object('isDefault', coalesce(${alias}.${isDefault}, false), 'hidden', coalesce(${alias}.${hidden}, false), 'pinned', coalesce(${alias}.${pinned}, false))`;

  return {
    ddl: `${table}${renderPolicy(makePolicy({ table: prefs, name: ctx.naming.rename("saved_view_preferences_read"), command: "select", roles: ["authenticated"], using: `${user} = (select auth.uid())` }), { target: prefs })}
`,
    functions: `
-- The caller's own default, hidden and pinned flags for a view they see, so
-- a member can open a shared view by default without the right to change it.
-- A null argument keeps the current value; one default per user and list.
create or replace function ${fn}(view_id uuid, make_default boolean, hide boolean, pin boolean)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_user uuid := auth.uid();
  v_row ${shared.views};
  v_pref ${prefs};
begin
  if v_user is null then
    ${fail("SAVED_VIEW_INVALID", "a preference needs a signed-in user", "22023")}
  end if;
  select * into v_row from ${shared.views} where ${v("id")} = set_view_preference.view_id;
  if not found or not ${shared.maySee("v_row")} then
    ${fail("SAVED_VIEW_NOT_FOUND", "saved view not found", "P0002")}
  end if;
  if set_view_preference.make_default then
    update ${prefs} p set ${isDefault} = false, ${updatedAt} = now()
    from ${shared.views} o
    where p.${user} = v_user and p.${isDefault} and p.${view} <> v_row.${v("id")}
      and o.${v("id")} = p.${view}
      and o.${v("tenant")} = v_row.${v("tenant")} and o.${v("list")} = v_row.${v("list")};
  end if;
  insert into ${prefs} as p (${view}, ${user}, ${tenant}, ${isDefault}, ${hidden}, ${pinned})
  values (v_row.${v("id")}, v_user, v_row.${v("tenant")},
    coalesce(set_view_preference.make_default, false),
    coalesce(set_view_preference.hide, false),
    coalesce(set_view_preference.pin, false))
  on conflict (${view}, ${user}) do update set
    ${isDefault} = coalesce(set_view_preference.make_default, p.${isDefault}),
    ${hidden} = coalesce(set_view_preference.hide, p.${hidden}),
    ${pinned} = coalesce(set_view_preference.pin, p.${pinned}),
    ${updatedAt} = now()
  returning * into v_pref;
  return jsonb_build_object('viewId', v_pref.${view}) || ${json("v_pref")};
end;
$$;
${userGrant(`${fn}(uuid, boolean, boolean, boolean)`)}
`,
    join: `
  left join ${prefs} p on p.${view} = v.${v("id")} and p.${user} = (select auth.uid())`,
    json: `,
    'preference', ${json("p")}`,
    value: json("p"),
  };
}

function contract(ctx: BlockSqlContext): readonly BlockSqlContractFunction[] {
  return [
    {
      name: "upsert_view",
      args: [
        "{id}",
        "text",
        "text",
        "text",
        "text",
        "text",
        "jsonb",
        "uuid",
        ...extraFieldsArg(extrasOf(ctx)).contract,
      ],
      returns: "jsonb",
    },
    { name: "list_views", args: ["{id}", "text"], returns: "jsonb" },
    { name: "page_saved_views", args: ["{id}", "jsonb"], returns: "jsonb" },
    { name: "get_view", args: ["uuid"], returns: "jsonb" },
    { name: "rank_view", args: ["uuid", "text"], returns: "boolean" },
    { name: "set_default_view", args: ["uuid", "boolean"], returns: "boolean" },
    { name: "delete_view", args: ["uuid"], returns: "boolean" },
    {
      name: "duplicate_view",
      args: ["uuid", "text", "text", "text"],
      returns: "jsonb",
    },
    ...publishContract(ctx),
    ...(ctx.hasTable("preferences")
      ? [
          {
            name: "set_view_preference",
            args: ["uuid", "boolean", "boolean", "boolean"],
            returns: "jsonb",
          },
        ]
      : []),
  ];
}

export const SAVED_VIEWS: BlockSqlDefinition = {
  name: "saved-views",
  scopes: ["tenant"],
  title: "Saved views",
  description:
    "Named, ranked list states (filters, sort, columns, grouping, density) for one user, a team or the whole tenant.",
  requires: ["memberships", "permissions"],
  integrates: ["outbox", "teams", "collections"],
  target: "schema",
  modes: ["managed", "custom"],
  version: 3,
  names: NAMES,
  contract,
  build,
};
