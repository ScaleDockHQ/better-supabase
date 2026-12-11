import type { BlockSqlContext } from "../context.ts";

import { sqlIdent } from "../../core/template.ts";
import { fail, userGrant } from "../shared.ts";

/** The value types a published column can declare. */
export const PUBLISHED_COLUMN_TYPES = [
  "text",
  "number",
  "boolean",
  "date",
  "datetime",
  "json",
] as const;

/** The channels a published view is read through. */
export const PUBLISHED_CHANNELS = ["api", "csv", "odata", "mcp"] as const;

/** Rows one call of a published view returns unless the publisher sets a cap. */
export const PUBLISHED_ROW_CAP_DEFAULT = 1000;

/** The most rows a publisher can allow one call. */
export const PUBLISHED_ROW_CAP_MAX = 10_000;

/** A tool name: lower snake case, 1 to 63 characters, starting with a letter. */
export const PUBLISHED_TOOL_NAME_PATTERN = "^[a-z][a-z0-9_]{0,62}$";

/** A published column name: a key of the list's row, 1 to 63 characters. */
export const PUBLISHED_COLUMN_NAME_PATTERN = "^[A-Za-z_][A-Za-z0-9_.]{0,62}$";

const textList = (values: readonly string[]): string =>
  values.map((value) => `'${value}'`).join(", ");

/** The logical columns the publish feature adds to the views table. */
export const PUBLISH_COLUMN_KEYS = [
  "published",
  "toolName",
  "publishedVersion",
  "publishedColumns",
  "publishedRowCap",
  "publishedDescription",
  "publishedAt",
] as const;

/** What `build` hands the publish parts. */
export interface PublishShared {
  readonly views: string;
  /** A boolean SQL expression: whether the caller sees the row `alias`. */
  readonly maySee: (alias: string) => string;
  /** The `saved_views.publish` permission, quoted. */
  readonly publish: string;
}

export interface PublishParts {
  /** Column definitions for the create table statement, with a leading comma. */
  readonly create: string;
  /** The unique index on the tool name. */
  readonly index: string;
  /** The functions. */
  readonly functions: string;
  /**
   * A statement for `upsert_view` that refuses a change to a published view the
   * caller may not publish, or one that would unpublish it silently.
   */
  readonly guard: string;
}

/**
 * Publishing a saved view (BS-I24): the view becomes a named, versioned,
 * read-only list that the API, a BI feed and an MCP tool serve. The view's own
 * query and the caller's rights decide the rows; this part stores the contract
 * (tool name, description, column allowlist, row cap and version) and logs each
 * use.
 */
export function publishParts(
  ctx: BlockSqlContext,
  shared: PublishShared,
): PublishParts | undefined {
  if (!PUBLISH_COLUMN_KEYS.every((key) => ctx.has("views", key))) {
    return undefined;
  }

  const c = (column: string): string => ctx.col("views", column);
  const fn = (name: string): string => ctx.fn(name);
  const views = shared.views;

  const [
    id,
    tenant,
    list,
    scope,
    name,
    state,
    published,
    toolName,
    version,
    columns,
    rowCap,
    description,
    publishedAt,
  ] = [
    c("id"),
    c("tenant"),
    c("list"),
    c("scope"),
    c("name"),
    c("state"),
    c("published"),
    c("toolName"),
    c("publishedVersion"),
    c("publishedColumns"),
    c("publishedRowCap"),
    c("publishedDescription"),
    c("publishedAt"),
  ];

  const definitions = [
    `${published} boolean not null default false`,
    `${toolName} text check (${toolName} ~ '${PUBLISHED_TOOL_NAME_PATTERN}')`,
    `${version} integer not null default 1 check (${version} >= 1)`,
    `${columns} jsonb check (${columns} is null or jsonb_typeof(${columns}) = 'array')`,
    `${rowCap} integer check (${rowCap} is null or ${rowCap} between 1 and ${String(PUBLISHED_ROW_CAP_MAX)})`,
    `${description} text check (${description} is null or length(${description}) between 1 and 500)`,
    `${publishedAt} timestamptz`,
  ];

  const can = (tenantExpr: string): string =>
    `(auth.role() = 'service_role' or ${ctx.scope.can(tenantExpr, shared.publish)})`;

  const definition = (alias: string): string =>
    `jsonb_build_object(
    'id', ${alias}.${id},
    'list', ${alias}.${list},
    'name', ${alias}.${name},
    'toolName', ${alias}.${toolName},
    'description', ${alias}.${description},
    'version', ${alias}.${version},
    'columns', ${alias}.${columns},
    'rowCap', ${alias}.${rowCap},
    'state', ${alias}.${state},
    'publishedAt', ${alias}.${publishedAt}
  )`;

  const notFound = fail(
    "SAVED_VIEW_NOT_FOUND",
    "saved view not found",
    "P0002",
  );

  const invalid = (message: string): string =>
    fail("SAVED_VIEW_PUBLISH_INVALID", message, "22023");

  const eventPayload = (row: string, versionExpr: string): string =>
    `jsonb_build_object('organizationId', ${row}.${tenant}, 'id', ${row}.${id}, 'toolName', ${row}.${toolName}, 'version', ${versionExpr})`;

  const recordPublication = (verb: "published" | "unpublished"): string =>
    ctx.record({
      type: `saved_view.${verb}`,
      payload: eventPayload("v_row", `v_row.${version}`),
      subject: `'saved-views/' || v_row.${id}::text`,
      tenant: `v_row.${tenant}`,
      audit: {
        category: "data",
        targetType: "saved_view",
        recordId: `v_row.${id}::text`,
        targetLabel: `v_row.${toolName}`,
        summary: `'${verb === "published" ? "Published" : "Unpublished"} saved view ' || v_row.${name} || ' as ' || v_row.${toolName}`,
      },
    });

  const run = ctx.audit({
    type: "saved_view.queried",
    payload: `jsonb_build_object('organizationId', v_row.${tenant}, 'id', log_view_run.view_id, 'toolName', v_row.${toolName}, 'version', v_row.${version}, 'rows', log_view_run.rows, 'channel', log_view_run.channel)`,
    subject: `'saved-views/' || log_view_run.view_id::text`,
    tenant: `v_row.${tenant}`,
    audit: {
      category: "read",
      targetType: "saved_view",
      recordId: "log_view_run.view_id::text",
      targetLabel: `v_row.${toolName}`,
      summary: `'Read ' || log_view_run.rows::text || ' row(s) of ' || v_row.${toolName} || ' through ' || log_view_run.channel`,
    },
  });

  return {
    create: `,\n  ${definitions.join(",\n  ")}`,
    index: `create unique index if not exists ${sqlIdent(`${ctx.tableName("views").name}_tool_name_idx`)} on ${views} (${tenant}, ${toolName}) where ${toolName} is not null;`,
    guard: `
    if v_row.${published} then
      if upsert_view.scope <> 'tenant' or upsert_view.list <> v_row.${list} then
        ${invalid("unpublish the view before moving it to another list or scope")}
      end if;
      if not ${can(`v_row.${tenant}`)} then
        ${fail("SAVED_VIEW_FORBIDDEN", "a published view needs saved_views.publish to change")}
      end if;
    end if;`,
    functions: `
-- Publishes a tenant view as a read-only list under tool_name (BS-I24). columns
-- is the allowlist, a list of { name, type }; row_cap bounds one call. The
-- contract is versioned: inside one version a column is never removed or
-- retyped and the tool name never changes, so a feed that reads it keeps
-- working. Change any of those with a higher version. An unpublished view keeps
-- its tool name, columns and version, so republishing continues the history.
create or replace function ${fn("publish_view")}(view_id uuid, tool_name text, description text, columns jsonb, row_cap integer default null, version integer default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row ${views};
  v_col jsonb;
  v_cap integer := coalesce(publish_view.row_cap, ${String(PUBLISHED_ROW_CAP_DEFAULT)});
  v_version integer;
begin
  select * into v_row from ${views} where ${id} = publish_view.view_id for update;
  if not found or not ${shared.maySee("v_row")} then
    ${notFound}
  end if;
  if not ${can(`v_row.${tenant}`)} then
    ${fail("SAVED_VIEW_FORBIDDEN", "not allowed to publish views")}
  end if;
  if v_row.${scope} <> 'tenant' then
    ${invalid("only a tenant view can be published")}
  end if;
  if publish_view.tool_name is null or publish_view.tool_name !~ '${PUBLISHED_TOOL_NAME_PATTERN}' then
    ${invalid("tool_name must be lower snake case, up to 63 characters, starting with a letter")}
  end if;
  if publish_view.description is null or btrim(publish_view.description) = '' or length(publish_view.description) > 500 then
    ${invalid("description must be 1 to 500 characters")}
  end if;
  if v_cap not between 1 and ${String(PUBLISHED_ROW_CAP_MAX)} then
    ${invalid(`row_cap must be between 1 and ${String(PUBLISHED_ROW_CAP_MAX)}`)}
  end if;
  if publish_view.columns is null or jsonb_typeof(publish_view.columns) <> 'array'
    or jsonb_array_length(publish_view.columns) not between 1 and 200 then
    ${invalid("columns must be a list of 1 to 200 { name, type } objects")}
  end if;
  for v_col in select e.value from jsonb_array_elements(publish_view.columns) e loop
    if jsonb_typeof(v_col) <> 'object'
      or jsonb_typeof(v_col -> 'name') is distinct from 'string'
      or (v_col ->> 'name') !~ '${PUBLISHED_COLUMN_NAME_PATTERN}'
      or (v_col ->> 'type') is null
      or (v_col ->> 'type') not in (${textList(PUBLISHED_COLUMN_TYPES)})
      or (v_col - 'name' - 'type') <> '{}'::jsonb then
      ${invalid(`each column needs a name and a type of ${PUBLISHED_COLUMN_TYPES.join(", ")}`)}
    end if;
  end loop;
  if (select count(distinct e.value ->> 'name') from jsonb_array_elements(publish_view.columns) e) <> jsonb_array_length(publish_view.columns) then
    ${invalid("a column name appears twice")}
  end if;
  if exists (
    select 1 from ${views} o
    where o.${tenant} = v_row.${tenant} and o.${toolName} = publish_view.tool_name and o.${id} <> v_row.${id}
  ) then
    ${fail("SAVED_VIEW_TOOL_NAME_TAKEN", "another view uses this tool name", "PT409")}
  end if;
  v_version := coalesce(publish_view.version, v_row.${version});
  if v_version < 1 then
    ${invalid("version must be 1 or higher")}
  end if;
  if v_row.${columns} is not null then
    if v_version < v_row.${version} then
      ${invalid("the version cannot go down")}
    end if;
    if v_version = v_row.${version} and (
      v_row.${toolName} is distinct from publish_view.tool_name
      or exists (
        select 1 from jsonb_array_elements(v_row.${columns}) o
        where not exists (
          select 1 from jsonb_array_elements(publish_view.columns) n
          where n.value ->> 'name' = o.value ->> 'name' and n.value ->> 'type' = o.value ->> 'type'
        )
      )
    ) then
      ${fail("SAVED_VIEW_BREAKING_CHANGE", "a column cannot be removed or retyped, and the tool name cannot change, inside a version; raise the version", "PT409")}
    end if;
  end if;
  update ${views} set
    ${published} = true,
    ${toolName} = publish_view.tool_name,
    ${description} = btrim(publish_view.description),
    ${columns} = publish_view.columns,
    ${rowCap} = v_cap,
    ${version} = v_version,
    ${publishedAt} = now()
  where ${id} = v_row.${id}
  returning * into v_row;
  ${recordPublication("published")}
  return ${definition("v_row")};
end;
$$;
${userGrant(`${fn("publish_view")}(uuid, text, text, jsonb, integer, integer)`)}

-- Takes a view off every channel at once. Its contract stays for a republish.
create or replace function ${fn("unpublish_view")}(view_id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row ${views};
begin
  select * into v_row from ${views} where ${id} = unpublish_view.view_id for update;
  if not found or not ${shared.maySee("v_row")} then
    ${notFound}
  end if;
  if not ${can(`v_row.${tenant}`)} then
    ${fail("SAVED_VIEW_FORBIDDEN", "not allowed to publish views")}
  end if;
  if not v_row.${published} then
    return false;
  end if;
  update ${views} set ${published} = false where ${id} = v_row.${id};
  ${recordPublication("unpublished")}
  return true;
end;
$$;
${userGrant(`${fn("unpublish_view")}(uuid)`)}

-- The published views the caller sees in a tenant, as invoker, so the read policy
-- decides. Published views are tenant views, so every member who reads views
-- sees them; whether the caller may read the underlying list is checked when
-- the list runs.
create or replace function ${fn("list_published_views")}(tenant ${ctx.idType})
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(${definition("v")} order by v.${toolName}), '[]'::jsonb)
  from ${views} v
  where v.${tenant} = list_published_views.tenant and v.${published}
$$;
${userGrant(`${fn("list_published_views")}(${ctx.idType})`)}

-- One published view by tool name, or null. It runs as invoker.
create or replace function ${fn("get_published_view")}(tenant ${ctx.idType}, tool_name text)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select ${definition("v")}
  from ${views} v
  where v.${tenant} = get_published_view.tenant
    and v.${toolName} = get_published_view.tool_name
    and v.${published}
$$;
${userGrant(`${fn("get_published_view")}(${ctx.idType}, text)`)}

-- One log entry for a read of a published view: how many rows left through
-- which channel (${PUBLISHED_CHANNELS.join(", ")}). The caller must see the view, so a log
-- entry names the caller. Nothing is written for a view that is not published.
create or replace function ${fn("log_view_run")}(view_id uuid, rows integer, channel text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row ${views};
begin
  if log_view_run.channel is null or log_view_run.channel not in (${textList(PUBLISHED_CHANNELS)}) then
    ${invalid(`channel must be one of ${PUBLISHED_CHANNELS.join(", ")}`)}
  end if;
  if log_view_run.rows is null or log_view_run.rows < 0 then
    ${invalid("rows must be zero or more")}
  end if;
  select * into v_row from ${views} where ${id} = log_view_run.view_id;
  if not found or not ${shared.maySee("v_row")} or not v_row.${published} then
    ${notFound}
  end if;
  ${run}
  return true;
end;
$$;
${userGrant(`${fn("log_view_run")}(uuid, integer, text)`)}
`,
  };
}

/** The contract entries of the publish functions. */
export function publishContract(
  ctx: BlockSqlContext,
): readonly {
  readonly name: string;
  readonly args: readonly string[];
  readonly returns: string;
}[] {
  if (!PUBLISH_COLUMN_KEYS.every((key) => ctx.has("views", key))) {
    return [];
  }

  return [
    {
      name: "publish_view",
      args: ["uuid", "text", "text", "jsonb", "integer", "integer"],
      returns: "jsonb",
    },
    { name: "unpublish_view", args: ["uuid"], returns: "boolean" },
    { name: "list_published_views", args: ["{id}"], returns: "jsonb" },
    { name: "get_published_view", args: ["{id}", "text"], returns: "jsonb" },
    {
      name: "log_view_run",
      args: ["uuid", "integer", "text"],
      returns: "boolean",
    },
  ];
}
