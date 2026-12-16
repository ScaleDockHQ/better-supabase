import type { TrashEvents } from "../../blocks/trash/events.ts";
import type {
  BlockSqlContext,
  BlockSqlContractFunction,
  BlockSqlEvents,
  BlockSqlNames,
} from "../context.ts";
import type { BlockContributes } from "../contributions.ts";
import type { BlockSqlDefinition } from "../module-types.ts";
import type { Subject } from "../subjects.ts";

import { sqlIdent, sqlString } from "../../core/template.ts";
import {
  filterAny,
  listBody,
  listDeclare,
  searchPattern,
} from "../list-template.ts";
import { policy as makePolicy, renderPolicy } from "../policy.ts";
import { loadRecord, requireTouched } from "../record-guard.ts";
import {
  extraFieldsArg,
  extraFieldsJson,
  fail,
  lockTable,
  pageSize,
  schemaPreamble,
  SERVICE_CALLER,
  serviceGrant,
  userGrant,
  writeExtraColumns,
} from "../shared.ts";
import { subjectWritable } from "../subject-write.ts";
import {
  qualifiedTable,
  subjectIdMatches,
  subjectReadable,
  subjectsOption,
} from "../subjects.ts";
import { keysetBefore } from "./keyset.ts";
import { OPERATIONS } from "./permissions-model.ts";

const PAYLOAD = [
  "organizationId",
  "subjectType",
  "subjectId",
  "id",
  "batchId",
] as const;

const EVENTS: BlockSqlEvents<TrashEvents> = {
  "subject.trashed": { subject: "trash-items", payload: PAYLOAD },
  "subject.restored": { subject: "trash-items", payload: PAYLOAD },
  "subject.purged": { subject: "trash-items", payload: PAYLOAD },
};

const NAMES: BlockSqlNames = {
  events: EVENTS,
  hooks: ["before_trash", "after_trash", "before_untrash", "after_untrash"],
  options: ["retentionDays", "deletedAt"],
  tables: {
    items: {
      name: "trash_items",
      app: {},
      lifecycle: {
        tenant: "tenant",
        user: "trashedBy",
        export: true,
        // The title copies the subject's name; an erasure blanks it and keeps
        // the row, so a restore or purge of the subject still finds it.
        erase: { mode: "anonymize", personal: ["title"], retention: "trash" },
      },
      columns: {
        id: "id",
        tenant: "tenant_id",
        subjectType: "subject_type",
        subjectId: "subject_id",
        title: "title",
        batch: "batch_id",
        depth: "depth",
        trashedBy: "trashed_by",
        trashedAt: "trashed_at",
        purgeAfter: "purge_at",
      },
    },
  },
};

const COLUMN = /^[a-z_][a-z0-9_]*$/;

interface Child {
  readonly type: string;
  readonly column: string;
}

interface Trashable {
  readonly type: string;
  readonly subject: Subject;
  readonly deletedAt: string;
  readonly title: string | undefined;
  /**
   * Columns no other live row in the tenant may share when this one is
   * restored.
   */
  readonly unique: readonly string[];
  /** Subjects whose `column` holds this subject's id, trashed with it. */
  readonly children: readonly Child[];
  /**
   * The column holding a legal hold's end time. A batch with a held subject is
   * not purged, and `purge_expired_trash` leaves it in the trash.
   */
  readonly held: string | undefined;
}

const isColumn = (value: unknown): value is string =>
  typeof value === "string" && COLUMN.test(value);

const isColumnList = (value: unknown): value is string[] =>
  Array.isArray(value) && value.every(isColumn);

interface ChildInput {
  readonly type?: unknown;
  readonly column?: unknown;
}

const isChildInput = (value: unknown): value is ChildInput =>
  typeof value === "object" && value !== null && !Array.isArray(value);

function childrenOf(value: unknown, where: string): readonly Child[] {
  if (value === undefined) {
    return [];
  }

  if (!Array.isArray(value)) {
    throw new TypeError(`${where} must be a list of { type, column }`);
  }

  return value.map((entry: unknown) => {
    if (
      !isChildInput(entry) ||
      typeof entry.type !== "string" ||
      !isColumn(entry.column)
    ) {
      throw new TypeError(`${where} must be a list of { type, column }`);
    }

    return { type: entry.type, column: entry.column };
  });
}

function trashable(ctx: BlockSqlContext): readonly Trashable[] {
  const where = `blocks.${ctx.instance}.on`;
  const explicit = ctx.on !== undefined;

  const list = subjectsOption(ctx, [
    "deletedAt",
    "title",
    "unique",
    "children",
    "held",
  ]).flatMap(([type, subject]): Trashable[] => {
    const extra = subject.extra;
    const deletedAt = extra["deletedAt"];

    if (deletedAt === undefined && !explicit) {
      return [];
    }

    if (!isColumn(deletedAt)) {
      throw new TypeError(
        `${where}.${type}.deletedAt must name the timestamptz column that marks a trashed row`,
      );
    }

    const title = extra["title"];

    if (title !== undefined && !isColumn(title)) {
      throw new TypeError(`${where}.${type}.title must be a column name`);
    }

    const unique = extra["unique"] ?? [];

    if (!isColumnList(unique)) {
      throw new TypeError(
        `${where}.${type}.unique must be a list of column names`,
      );
    }

    const held = extra["held"];

    if (held !== undefined && !isColumn(held)) {
      throw new TypeError(
        `${where}.${type}.held must name the timestamptz column that ends a legal hold`,
      );
    }

    return [
      {
        type,
        subject,
        deletedAt,
        title,
        unique,
        children: childrenOf(extra["children"], `${where}.${type}.children`),
        held,
      },
    ];
  });

  const types = new Set(list.map((entry) => entry.type));

  for (const entry of list) {
    for (const child of entry.children) {
      if (!types.has(child.type)) {
        throw new TypeError(
          `${where}.${entry.type}.children: "${child.type}" is not a subject type trash can hold`,
        );
      }
    }
  }

  return list;
}

/**
 * The subject types trash can hold, for a module that trashes through
 * `trash_cascade`.
 */
export function trashTypes(ctx: BlockSqlContext): ReadonlySet<string> {
  return new Set(trashable(ctx).map((entry) => entry.type));
}

const tenantColumn = (subject: Subject): string =>
  sqlIdent(
    typeof subject.tenant === "string" ? subject.tenant : "organization_id",
  );

function trashCase(list: readonly Trashable[], unsupported: string): string {
  if (list.length === 0) {
    return unsupported;
  }

  const statement = `case trash_cascade.subject_type
${list
  .map(
    (entry) => `    when ${sqlString(entry.type)} then
      update ${qualifiedTable(entry.subject.table)} s set ${sqlIdent(entry.deletedAt)} = now()
        where ${subjectIdMatches(entry.subject, "trash_cascade.subject_id")}
          and s.${tenantColumn(entry.subject)} = trash_cascade.tenant
          and s.${sqlIdent(entry.deletedAt)} is null
        returning ${entry.title === undefined ? "null::text" : `s.${sqlIdent(entry.title)}::text`} into v_title;`,
  )
  .join("\n")}
    else
      ${unsupported}
  end case;`;

  return requireTouched(statement, "return 0;");
}

function childrenCase(list: readonly Trashable[], cascade: string): string {
  const byType = new Map(list.map((entry) => [entry.type, entry]));

  const whens = list
    .filter((entry) => entry.children.length > 0)
    .map((entry) => {
      const loops = entry.children.flatMap((child) => {
        const target = byType.get(child.type);

        if (target === undefined) {
          return [];
        }

        return `      for v_child in
        select c.${sqlIdent(target.subject.id ?? "id")}::text from ${qualifiedTable(target.subject.table)} c
        where c.${sqlIdent(child.column)} = better_supabase.try_column_type(trash_cascade.subject_id, (null::${qualifiedTable(target.subject.table)}).${sqlIdent(child.column)})
          and c.${tenantColumn(target.subject)} = trash_cascade.tenant
          and c.${sqlIdent(target.deletedAt)} is null
      loop
        v_count := v_count + ${cascade}(trash_cascade.tenant, ${sqlString(child.type)}, v_child, trash_cascade.batch, trash_cascade.depth + 1, trash_cascade.actor);
      end loop;`;
      });

      return `    when ${sqlString(entry.type)} then
${loops.join("\n")}`;
    });

  if (whens.length === 0) {
    return "";
  }

  return `case trash_cascade.subject_type
${whens.join("\n")}
    else null;
  end case;`;
}

function untrashCase(list: readonly Trashable[]): string {
  if (list.length === 0) {
    return "null;";
  }

  return `case v_item.subject_type
${list
  .map((entry) => {
    const table = qualifiedTable(entry.subject.table);
    const id = sqlIdent(entry.subject.id ?? "id");

    const conflict =
      entry.unique.length === 0
        ? ""
        : `
      if exists (
        select 1 from ${table} s
        join ${table} o on o.${tenantColumn(entry.subject)} = s.${tenantColumn(entry.subject)}
          and o.${id} <> s.${id}
          and o.${sqlIdent(entry.deletedAt)} is null
          and ${entry.unique.map((column) => `o.${sqlIdent(column)} = s.${sqlIdent(column)}`).join(" and ")}
        where ${subjectIdMatches(entry.subject, "v_item.subject_id")}
      ) then
        ${fail("TRASH_RESTORE_CONFLICT", `another ${entry.type} already uses this ${entry.unique.join(", ")}`, "23505")}
      end if;`;

    return `    when ${sqlString(entry.type)} then${conflict}
      update ${table} s set ${sqlIdent(entry.deletedAt)} = null
        where ${subjectIdMatches(entry.subject, "v_item.subject_id")};`;
  })
  .join("\n")}
    else null;
  end case;`;
}

function purgeCase(list: readonly Trashable[]): string {
  if (list.length === 0) {
    return "null;";
  }

  return `case v_item.subject_type
${list
  .map(
    (entry) => `    when ${sqlString(entry.type)} then
      delete from ${qualifiedTable(entry.subject.table)} s
        where ${subjectIdMatches(entry.subject, "v_item.subject_id")};`,
  )
  .join("\n")}
    else null;
  end case;`;
}

/**
 * Whether a trash item's subject is under a legal hold. `heldCase` reads the
 * item's subject type and id from the given columns.
 */
function heldCase(
  list: readonly Trashable[],
  item: string,
  subjectType: string,
  subjectId: string,
): string {
  const entries = list.flatMap((entry) =>
    entry.held === undefined
      ? []
      : [{ type: entry.type, subject: entry.subject, held: entry.held }],
  );

  if (entries.length === 0) {
    return "false";
  }

  return `case ${item}.${subjectType}
${entries
  .map(
    (entry) => `    when ${sqlString(entry.type)} then exists (
      select 1 from ${qualifiedTable(entry.subject.table)} s
      where ${subjectIdMatches(entry.subject, `${item}.${subjectId}`)}
        and s.${sqlIdent(entry.held)} is not null
        and s.${sqlIdent(entry.held)} > now()
    )`,
  )
  .join("\n")}
    else false
  end`;
}

function build(ctx: BlockSqlContext): string {
  if (ctx.mode === "custom") {
    return "";
  }

  const items = ctx.table("items");
  const c = (column: string): string => ctx.col("items", column);
  const read = ctx.permission("read", OPERATIONS["trash.read"]);
  const create = ctx.permission("create", OPERATIONS["trash.create"]);
  const restore = ctx.permission("restore", OPERATIONS["trash.restore"]);
  const manage = ctx.permission("manage", OPERATIONS["trash.manage"]);
  const list = trashable(ctx);
  const subjects = list.map((entry) => [entry.type, entry.subject] as const);
  const retention = ctx.number("retentionDays", 30);

  if (!Number.isInteger(retention) || retention < 0) {
    throw new TypeError(
      "blocks.trash.options.retentionDays must be a whole number of days, or 0 to keep trash until it is purged",
    );
  }

  const fn = (name: string): string => ctx.fn(name);
  const cascade = fn("trash_cascade");

  const heldItem = (item: string): string =>
    heldCase(list, item, c("subjectType"), c("subjectId"));

  const anyHeld = list.some((entry) => entry.held !== undefined);

  const record = (event: string, id: string, item: string): string =>
    ctx.record({
      type: event,
      payload: `jsonb_build_object('organizationId', ${item}.${c("tenant")}, 'subjectType', ${item}.${c("subjectType")}, 'subjectId', ${item}.${c("subjectId")}, 'id', ${id}, 'batchId', ${item}.${c("batch")})`,
      subject: `'trash-items/' || ${id}::text`,
      tenant: `${item}.${c("tenant")}`,
      audit: {
        category: "data",
        targetType: "trash_item",
        recordId: `${id}::text`,
        summary: `${sqlString(event.replace("subject.", ""))} || ' ' || ${item}.${c("subjectType")} || ' ' || ${item}.${c("subjectId")}`,
      },
    });

  const notFound = fail("TRASH_NOT_FOUND", "trash item not found", "P0002");

  // An item answers as missing to a caller who can't read the organization's
  // trash, as the items' read policy decides.
  const hidden = (tenant: string, missing: string): string =>
    `if not (${SERVICE_CALLER} or ${ctx.can("tenant", tenant, read)}) then
    ${missing}
  end if;`;

  // The root item's extra columns, such as a reason: trash() sets them, list_trash returns them.
  const extras = ctx.extraColumns("items", ["fields", "batchId", "count"]);

  const trashKey = { expr: `x.${c("id")}`, dir: "asc", type: "uuid" } as const;

  const trashNewest = [
    { expr: `x.${c("trashedAt")}`, dir: "desc", type: "timestamptz" },
    trashKey,
  ] as const;

  const trashPage = {
    name: "page_trash",
    from: `(select s.*, (select count(*) from ${items} b where b.${c("batch")} = s.${c("batch")})::integer as n from ${items} s)`,
    alias: "x",
    where: [
      `x.${c("tenant")} = page_trash.tenant`,
      `x.${c("depth")} = 0`,
      filterAny("subjectType", `x.${c("subjectType")}`),
      `(v_search is null or x.${c("title")} ilike v_search)`,
      `(${SERVICE_CALLER} or ${subjectReadable(ctx, subjects, { type: `x.${c("subjectType")}`, id: `x.${c("subjectId")}`, tenant: `x.${c("tenant")}` })})`,
    ],
    keys: trashNewest,
    sorts: {
      trashedAt: trashNewest,
      subjectType: [
        { expr: `x.${c("subjectType")}`, dir: "asc", type: "text" },
        trashKey,
      ],
      purgeAfter: [
        {
          expr: `coalesce(x.${c("purgeAfter")}, 'infinity'::timestamptz)`,
          dir: "asc",
          type: "timestamptz",
        },
        trashKey,
      ],
    },
    facets: { subjectType: `x.${c("subjectType")}` },
    rowJson: `jsonb_build_object('id', x.${c("id")}, 'subjectType', x.${c("subjectType")}, 'subjectId', x.${c("subjectId")}, 'title', x.${c("title")}, 'batchId', x.${c("batch")}, 'count', x.n, 'trashedBy', x.${c("trashedBy")}, 'trashedAt', x.${c("trashedAt")}, 'purgeAfter', x.${c("purgeAfter")}${extraFieldsJson("x", extras)})`,
    defaultLimit: 50,
    maxLimit: 200,
    invalid: (message: string) => fail("TRASH_INVALID", message, "22023"),
  } as const;

  const extra = extraFieldsArg(extras);

  const tables = ctx.manages
    ? `create table if not exists ${items} (
  ${c("id")} uuid primary key default gen_random_uuid(),
  ${c("tenant")} ${ctx.idType} not null,
  ${c("subjectType")} text not null,
  ${c("subjectId")} text not null,
  ${c("title")} text,
  ${c("batch")} uuid not null,
  ${c("depth")} integer not null default 0 check (${c("depth")} >= 0),
  ${c("trashedBy")} uuid,
  ${c("trashedAt")} timestamptz not null default now(),
  ${c("purgeAfter")} timestamptz,
  unique (${c("subjectType")}, ${c("subjectId")})
);
create index if not exists ${sqlIdent(`${ctx.tableName("items").name}_tenant_idx`)} on ${items} (${c("tenant")}, ${c("trashedAt")} desc, ${c("id")} desc);
create index if not exists ${sqlIdent(`${ctx.tableName("items").name}_batch_idx`)} on ${items} (${c("batch")});
${lockTable(items, { read: true })}
${renderPolicy(makePolicy({ table: items, name: "trash_items_read", command: "select", roles: ["authenticated"], using: ctx.scope.check(c("tenant"), read) }), { target: items })}
`
    : "";

  const children = childrenCase(list, cascade);

  return `${schemaPreamble(ctx)}
${tables}
-- Marks one subject row trashed, records it, then trashes the rows the
-- subject's children options point at, in the same batch.
create or replace function ${cascade}(tenant ${ctx.idType}, subject_type text, subject_id text, batch uuid, depth integer, actor uuid)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_title text;
  v_count integer := 1;
  v_child text;
  v_item ${items}%rowtype;
begin
  ${trashCase(list, fail("TRASH_UNSUPPORTED", "this subject type has no deletedAt column", "22023"))}
  delete from ${items} i
    where i.${c("subjectType")} = trash_cascade.subject_type and i.${c("subjectId")} = trash_cascade.subject_id;
  insert into ${items} (${c("tenant")}, ${c("subjectType")}, ${c("subjectId")}, ${c("title")}, ${c("batch")}, ${c("depth")}, ${c("trashedBy")}, ${c("trashedAt")}, ${c("purgeAfter")})
  values (trash_cascade.tenant, trash_cascade.subject_type, trash_cascade.subject_id, v_title, trash_cascade.batch, trash_cascade.depth, trash_cascade.actor, now(), ${retention === 0 ? "null" : `now() + make_interval(days => ${String(retention)})`})
  returning * into v_item;
  ${record("subject.trashed", `v_item.${c("id")}`, "v_item")}
  ${children}
  return v_count;
end;
$$;
revoke execute on function ${cascade}(${ctx.idType}, text, text, uuid, integer, uuid) from public, anon, authenticated;

-- fields: the extra columns (columns your schema files add) of the
-- subject's trash item.
${extra.drop(fn("trash"), `${ctx.idType}, text, text`)}
create or replace function ${fn("trash")}(tenant ${ctx.idType}, subject_type text, subject_id text${extra.param})
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_batch uuid := gen_random_uuid();
  v_count integer;
  v_id uuid;
begin
  if not (${SERVICE_CALLER} or (${ctx.can("tenant", "trash.tenant", create)} and ${subjectReadable(ctx, subjects, { type: "trash.subject_type", id: "trash.subject_id", tenant: "trash.tenant" })} and ${subjectWritable(ctx, subjects, { type: "trash.subject_type", tenant: "trash.tenant" })})) then
    ${fail("TRASH_FORBIDDEN", "not allowed to trash this record")}
  end if;
  ${ctx.hook("before_trash", [
    [ctx.idType, "trash.tenant"],
    ["text", "trash.subject_type"],
    ["text", "trash.subject_id"],
  ])}
  v_count := ${cascade}(trash.tenant, trash.subject_type, trash.subject_id, v_batch, 0, auth.uid());
  if v_count = 0 then
    ${fail("TRASH_NOT_FOUND", "no live record to trash", "P0002")}
  end if;
  select i.${c("id")} into v_id from ${items} i
    where i.${c("subjectType")} = trash.subject_type and i.${c("subjectId")} = trash.subject_id;${writeExtraColumns(items, extras, "trash.fields", `x.${c("id")} = v_id`)}
  ${ctx.hook("after_trash", [
    ["uuid", "v_id"],
    ["uuid", "v_batch"],
  ])}
  return jsonb_build_object('id', v_id, 'batchId', v_batch, 'count', v_count);
end;
$$;
${userGrant(`${fn("trash")}(${ctx.idType}, text, text${extra.type})`)}

-- Restores every row of a batch, after checking the unique columns. The
-- caller deletes the batch's items, so the read-only guard sees its write.
create or replace function ${fn("trash_restore_batch")}(batch uuid)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_item ${items}%rowtype;
  v_count integer := 0;
begin
  for v_item in select * from ${items} where ${c("batch")} = trash_restore_batch.batch order by ${c("depth")} loop
    ${untrashCase(list)}
    ${record("subject.restored", `v_item.${c("id")}`, "v_item")}
    v_count := v_count + 1;
  end loop;
  return v_count;
end;
$$;
revoke execute on function ${fn("trash_restore_batch")}(uuid) from public, anon, authenticated;

create or replace function ${fn("restore_trash")}(item_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_root ${items}%rowtype;
  v_count integer;
begin
  ${loadRecord(
    `select r.* into v_root from ${items} i
    join ${items} r on r.${c("batch")} = i.${c("batch")} and r.${c("depth")} = 0
    where i.${c("id")} = restore_trash.item_id;`,
    notFound,
    hidden(`v_root.${c("tenant")}`, notFound),
  )}
  if not (${SERVICE_CALLER} or (${ctx.can("tenant", `v_root.${c("tenant")}`, restore)} and ${subjectWritable(ctx, subjects, { type: `v_root.${c("subjectType")}`, tenant: `v_root.${c("tenant")}` })})) then
    ${fail("TRASH_FORBIDDEN", "not allowed to restore this record")}
  end if;
  ${ctx.hook("before_untrash", [["uuid", `v_root.${c("id")}`]])}
  v_count := ${fn("trash_restore_batch")}(v_root.${c("batch")});
  delete from ${items} where ${c("batch")} = v_root.${c("batch")};
  ${ctx.hook("after_untrash", [
    ["uuid", `v_root.${c("id")}`],
    ["uuid", `v_root.${c("batch")}`],
  ])}
  return jsonb_build_object('id', v_root.${c("id")}, 'batchId', v_root.${c("batch")}, 'subjectType', v_root.${c("subjectType")}, 'subjectId', v_root.${c("subjectId")}, 'count', v_count);
end;
$$;
${userGrant(`${fn("restore_trash")}(uuid)`)}

-- The trashed batches, newest first; before and before_id (the last item's
-- trashedAt and id) page back.
drop function if exists ${fn("list_trash")}(${ctx.idType}, text, integer, timestamptz);
create or replace function ${fn("list_trash")}(tenant ${ctx.idType}, subject_type text default null, page_size integer default 50, before timestamptz default null, before_id uuid default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_rows jsonb;
begin
  if not (${SERVICE_CALLER} or ${ctx.can("tenant", "list_trash.tenant", read)}) then
    ${fail("TRASH_FORBIDDEN", "not allowed to read this organization's trash")}
  end if;
  select coalesce(jsonb_agg(jsonb_build_object('id', t.${c("id")}, 'subjectType', t.${c("subjectType")}, 'subjectId', t.${c("subjectId")}, 'title', t.${c("title")}, 'batchId', t.${c("batch")}, 'count', t.n, 'trashedBy', t.${c("trashedBy")}, 'trashedAt', t.${c("trashedAt")}, 'purgeAfter', t.${c("purgeAfter")}${extraFieldsJson("t", extras)}) order by t.${c("trashedAt")} desc, t.${c("id")} desc), '[]'::jsonb)
    into v_rows
  from (
    select x.*, (select count(*) from ${items} b where b.${c("batch")} = x.${c("batch")})::integer as n
    from ${items} x
    where x.${c("tenant")} = list_trash.tenant
      and x.${c("depth")} = 0
      and (list_trash.subject_type is null or x.${c("subjectType")} = list_trash.subject_type)
      and ${keysetBefore(`x.${c("trashedAt")}`, `x.${c("id")}`, "list_trash.before", "list_trash.before_id")}
      and (${SERVICE_CALLER} or ${subjectReadable(ctx, subjects, { type: `x.${c("subjectType")}`, id: `x.${c("subjectId")}`, tenant: `x.${c("tenant")}` })})
    order by x.${c("trashedAt")} desc, x.${c("id")} desc
    limit ${pageSize("list_trash.page_size", 50, 200)}
  ) t;
  return v_rows;
end;
$$;
${userGrant(`${fn("list_trash")}(${ctx.idType}, text, integer, timestamptz, uuid)`)}

-- One trashed batch per row, newest first (ADR 1077). It runs as definer like
-- list_trash and applies the same read checks. filters is { subjectType (a
-- value or a list), search (title), sort (trashedAt, subjectType, purgeAfter),
-- direction, facet, count, limit, after, paged, total, totalCap }.
create or replace function ${fn("page_trash")}(tenant ${ctx.idType}, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_trash.filters, '{}'::jsonb);
  v_search text := ${searchPattern()};
  ${listDeclare(trashPage)}
begin
  if not (${SERVICE_CALLER} or ${ctx.can("tenant", "page_trash.tenant", read)}) then
    ${fail("TRASH_FORBIDDEN", "not allowed to read this organization's trash")}
  end if;
  ${listBody(trashPage)}
end;
$$;
${userGrant(`${fn("page_trash")}(${ctx.idType}, jsonb)`)}

-- One trashed batch by its root item id, or null.
create or replace function ${fn("get_trash")}(item_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_row jsonb;
  v_tenant ${ctx.idType};
begin
  select x.${c("tenant")} into v_tenant from ${items} x where x.${c("id")} = get_trash.item_id and x.${c("depth")} = 0;
  if v_tenant is null then
    return null;
  end if;
  ${hidden("v_tenant", "return null;")}
  select jsonb_build_object('id', t.${c("id")}, 'subjectType', t.${c("subjectType")}, 'subjectId', t.${c("subjectId")}, 'title', t.${c("title")}, 'batchId', t.${c("batch")}, 'count', t.n, 'trashedBy', t.${c("trashedBy")}, 'trashedAt', t.${c("trashedAt")}, 'purgeAfter', t.${c("purgeAfter")}${extraFieldsJson("t", extras)})
    into v_row
  from (
    select x.*, (select count(*) from ${items} b where b.${c("batch")} = x.${c("batch")})::integer as n
    from ${items} x
    where x.${c("id")} = get_trash.item_id
      and (${SERVICE_CALLER} or ${subjectReadable(ctx, subjects, { type: `x.${c("subjectType")}`, id: `x.${c("subjectId")}`, tenant: `x.${c("tenant")}` })})
  ) t;
  return v_row;
end;
$$;
${userGrant(`${fn("get_trash")}(uuid)`)}

-- Deletes a batch's rows for good, children first.
create or replace function ${fn("trash_purge_batch")}(batch uuid)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_item ${items}%rowtype;
  v_count integer := 0;
begin
  for v_item in select * from ${items} where ${c("batch")} = trash_purge_batch.batch order by ${c("depth")} desc loop
    if (${heldItem("v_item")}) then
      ${fail("TRASH_HELD", "a record in this batch is under a legal hold", "42501")}
    end if;
    ${purgeCase(list)}
    ${record("subject.purged", `v_item.${c("id")}`, "v_item")}
    v_count := v_count + 1;
  end loop;
  delete from ${items} where ${c("batch")} = trash_purge_batch.batch;
  return v_count;
end;
$$;
revoke execute on function ${fn("trash_purge_batch")}(uuid) from public, anon, authenticated;

create or replace function ${fn("purge_trash")}(item_id uuid)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tenant ${ctx.idType};
  v_batch uuid;
begin
  select ${c("tenant")}, ${c("batch")} into v_tenant, v_batch from ${items} where ${c("id")} = purge_trash.item_id;
  if v_batch is null then
    ${notFound}
  end if;
  ${hidden("v_tenant", notFound)}
  if not (${SERVICE_CALLER} or ${ctx.can("tenant", "v_tenant", manage)}) then
    ${fail("TRASH_FORBIDDEN", "not allowed to empty the trash")}
  end if;
  return ${fn("trash_purge_batch")}(v_batch);
end;
$$;
${userGrant(`${fn("purge_trash")}(uuid)`)}

-- Purges batches past their retention. Run it nightly, e.g. from pg_cron:
--   select cron.schedule('purge-trash', '15 3 * * *', 'select ${fn("purge_expired_trash")}()');
create or replace function ${fn("purge_expired_trash")}(max_batches integer default 100)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_batch uuid;
  v_count integer := 0;
begin
  for v_batch in
    select t.${c("batch")} from ${items} t
    where t.${c("depth")} = 0 and t.${c("purgeAfter")} <= now()
      and not ${ctx.held("trash", `t.${c("tenant")}`)}${
        anyHeld
          ? `
      and not exists (
        select 1 from ${items} b
        where b.${c("batch")} = t.${c("batch")}
          and ${heldItem("b")}
      )`
          : ""
      }
    order by t.${c("purgeAfter")}
    limit greatest(coalesce(purge_expired_trash.max_batches, 100), 1)
  loop
    v_count := v_count + ${fn("trash_purge_batch")}(v_batch);
  end loop;
  return v_count;
end;
$$;
${serviceGrant(`${fn("purge_expired_trash")}(integer)`)}

-- For policies: \`using (not ${fn("is_trashed")}('doc', id::text))\` hides
-- trashed rows where the table's own deletedAt column isn't checked.
create or replace function ${fn("is_trashed")}(subject_type text, subject_id text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from ${items}
    where ${c("subjectType")} = is_trashed.subject_type and ${c("subjectId")} = is_trashed.subject_id
  )
$$;
${userGrant(`${fn("is_trashed")}(text, text)`)}
`;
}

function contract(ctx: BlockSqlContext): readonly BlockSqlContractFunction[] {
  const extra = extraFieldsArg(
    ctx.extraColumns("items", ["fields", "batchId", "count"]),
  ).contract;

  return [
    {
      name: "trash",
      args: ["{id}", "text", "text", ...extra],
      returns: "jsonb",
    },
    { name: "restore_trash", args: ["uuid"], returns: "jsonb" },
    { name: "purge_trash", args: ["uuid"], returns: "integer" },
    { name: "is_trashed", args: ["text", "text"], returns: "boolean" },
  ];
}

const CONTRIBUTES: BlockContributes = {
  housekeeping: (own) => [
    {
      job: own.fnName("purge_expired_trash"),
      function: own.fn("purge_expired_trash"),
      every: "1 day",
    },
  ],
  "bulk-actions": (own) => [
    {
      name: "trash.trash",
      run: `perform ${own.fn("trash")}(bulk_row.tenant, bulk_row.subject_type, bulk_row.subject_id);`,
    },
  ],
};

export const TRASH: BlockSqlDefinition = {
  contributes: CONTRIBUTES,
  name: "trash",
  scopes: ["tenant"],
  title: "Trash",
  description:
    "Soft delete through each subject's deletedAt column: trash with children in one batch, restore with unique checks, a list per organization, and purge after a retention period, skipped for subjects under a legal hold.",
  requires: ["memberships", "permissions", "housekeeping"],
  integrates: ["outbox", "audit", "data-lifecycle"],
  target: "schema",
  modes: ["managed", "custom"],
  version: 3,
  names: NAMES,
  contract,
  build,
};
