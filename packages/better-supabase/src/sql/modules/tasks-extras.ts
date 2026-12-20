import type { BlockSqlContext, BlockSqlContractFunction } from "../context.ts";
import type { TaskNames } from "./tasks-functions.ts";

import { sqlString, sqlIdent } from "../../core/template.ts";
import { policy as makePolicy, renderPolicy } from "../policy.ts";
import { RANK_KEY_PATTERN, rankAfter } from "../rank-sql.ts";
import { requireTouched } from "../record-guard.ts";
import { orShared } from "../scope.ts";
import { columnsObject, fail, serviceGrant, userGrant } from "../shared.ts";
import { lockModuleTable } from "./over-app.ts";

/**
 * The reminders rule table a work item's recurrence lives in, when it has one
 * and the items table has the column that links a repeat to its source.
 */
function recurrenceRules(
  ctx: BlockSqlContext,
):
  | { readonly table: string; readonly col: (column: string) => string }
  | undefined {
  const r = ctx.installed("reminders") ? ctx.of("reminders") : undefined;

  if (
    r === undefined ||
    r.mode === "custom" ||
    !r.has("rules", "rrule") ||
    !ctx.has("items", "recursFrom")
  ) {
    return;
  }

  return {
    table: r.table("rules"),
    col: (column: string): string => r.col("rules", column),
  };
}

function watchable(ctx: BlockSqlContext): boolean {
  return (
    ctx.installed("notifications") &&
    ctx.of("notifications").hasTable("subscriptions")
  );
}

function attachable(ctx: BlockSqlContext): boolean {
  return (
    ctx.installed("attachments") && ctx.of("attachments").mode !== "custom"
  );
}

/**
 * The checklist table, with its read policy; empty when the module doesn't
 * manage tables.
 */
export function checklistTable(ctx: BlockSqlContext, n: TaskNames): string {
  if (!ctx.manages) {
    return "";
  }

  const { t, c } = n;
  const k = (column: string): string => c("checklist", column);
  const w = (column: string): string => c("items", column);

  // A column definition, left out when the app maps the column to null.
  const column = (
    logical: string,
    definition: (name: string) => string,
  ): string =>
    ctx.has("checklist", logical) ? `\n  ${definition(k(logical))},` : "";

  const recurs = ctx.has("items", "recursFrom")
    ? `
alter table ${t("items")} add column if not exists ${w("recursFrom")} uuid references ${t("items")} (${w("id")}) on delete set null;
create unique index if not exists ${sqlIdent(`${ctx.tableName("items").name}_recurs_from_idx`)} on ${t("items")} (${w("recursFrom")});`
    : "";

  if (!ctx.hasTable("checklist")) {
    return `${recurs}
`;
  }

  const name = ctx.tableName("checklist").name;

  return `${recurs}

create table if not exists ${t("checklist")} (
  ${k("id")} uuid primary key default gen_random_uuid(),
  ${k("tenant")} ${ctx.idType} not null,
  ${k("item")} uuid not null references ${t("items")} (${w("id")}) on delete cascade,
  ${k("title")} text not null check (length(${k("title")}) between 1 and 500),
  ${k("done")} boolean not null default false,${column("doneAt", (name) => `${name} timestamptz`)}${column("doneBy", (name) => `${name} uuid`)}
  ${k("rank")} text collate "C" not null check (${k("rank")} ~ ${RANK_KEY_PATTERN}),${column("createdBy", (name) => `${name} uuid`)}
  ${k("createdAt")} timestamptz not null default now()
);
create index if not exists ${sqlIdent(ctx.tableName("checklist").name.replace(/items$/, "item_idx"))} on ${t("checklist")} (${k("item")}, ${k("rank")});
${lockModuleTable(ctx, "checklist", { read: true })}
${renderPolicy(makePolicy({ table: t("checklist"), name: `${name}_read`, command: "select", roles: ["authenticated"], using: ctx.scope.check(k("tenant"), n.read) }), { target: t("checklist") })}
`;
}

/**
 * The keys `row()` adds to a work item: `checklist` ({ total, done }) and, with
 * reminders, `recurrence` ({ rrule, tzid, dtstart } or null).
 */
export function itemExtrasJson(
  ctx: BlockSqlContext,
  n: TaskNames,
  alias: string,
): string {
  const k = (column: string): string => n.c("checklist", column);
  const w = (column: string): string => n.c("items", column);
  const rules = recurrenceRules(ctx);

  const recurrence =
    rules === undefined
      ? ""
      : `,\n      'recurrence', (\n        select jsonb_build_object(\n          'rrule', rr.${rules.col("rrule")},\n          'tzid', rr.${rules.col("tzid")},\n          'dtstart', rr.${rules.col("dtstart")}\n        )\n        from ${rules.table} rr\n        where rr.${rules.col("tenant")} = ${alias}.${w("tenant")}\n          and rr.${rules.col("subjectType")} = ${sqlString(n.type)}\n          and rr.${rules.col("subjectId")} = ${alias}.${w("id")}::text\n      )`;

  const checklist = ctx.hasTable("checklist")
    ? `(\n        select jsonb_build_object(\n          'total', count(*),\n          'done', count(*) filter (where rk.${k("done")})\n        )\n        from ${n.t("checklist")} rk\n        where rk.${k("item")} = ${alias}.${w("id")}\n      )`
    : "null";

  return `jsonb_build_object(\n      'checklist', ${checklist}${recurrence}\n    )`;
}

/**
 * PL/pgSQL that links the caller's own attachments without a subject (`ids`, a
 * jsonb list) to item `alias`. Empty without attachments.
 */
export function linkAttachmentsSql(
  ctx: BlockSqlContext,
  n: TaskNames,
  alias: string,
  ids: string,
): string {
  if (!attachable(ctx)) {
    return `if jsonb_array_length(coalesce(${ids}, '[]'::jsonb)) > 0 then
      ${fail("TASK_ATTACHMENTS_UNAVAILABLE", "install the attachments block to attach files", "0A000")}
    end if;`;
  }

  const at = ctx.of("attachments");
  const f = (column: string): string => at.col("attachments", column);
  const w = (column: string): string => n.c("items", column);
  const path = at.text("path", "{organization_id}/attachments/{id}");

  if (path.includes("{subject_")) {
    return `if jsonb_array_length(coalesce(${ids}, '[]'::jsonb)) > 0 then
      ${fail("TASK_ATTACHMENTS_PATH", "the attachments path names the subject, so a file can't move onto an item", "0A000")}
    end if;`;
  }

  return `if jsonb_typeof(coalesce(${ids}, '[]'::jsonb)) <> 'array' then
      ${fail("TASK_ATTACHMENTS_INVALID", "attachments must be a list of attachment ids", "22023")}
    end if;
    if jsonb_array_length(coalesce(${ids}, '[]'::jsonb)) > 0 then
      update ${at.table("attachments")} f set ${f("subjectType")} = ${sqlString(n.type)}, ${f("subjectId")} = ${alias}.${w("id")}::text
      where f.${f("id")} = any (array(select jsonb_array_elements_text(${ids})::uuid))
        and f.${f("tenant")} = ${alias}.${w("tenant")}
        and (f.${f("subjectType")} is null or (f.${f("subjectType")} = ${sqlString(n.type)} and f.${f("subjectId")} = ${alias}.${w("id")}::text))
        and (${n.service} or f.${f("uploadedBy")} = auth.uid());
      get diagnostics v_linked = row_count;
      if v_linked <> (select count(distinct x) from jsonb_array_elements_text(${ids}) x) then
        ${fail("TASK_ATTACHMENTS_INVALID", "attach only your own files in this organization that aren't on another subject", "22023")}
      end if;
    end if;`;
}

/** The checklist, recurrence, watcher and read functions of the tasks module. */
export function taskExtraFunctions(
  ctx: BlockSqlContext,
  n: TaskNames,
  row: (alias: string) => string,
  record: (type: string, alias: string, extra?: string) => string,
): string {
  const { fn, t, c, e } = n;
  const w = (column: string): string => c("items", column);
  const k = (column: string): string => c("checklist", column);

  // A write share lets a member change the item without the role; it never
  // reaches the delete functions.
  const editable = (alias: string): string =>
    `(${n.service} or ${ctx.scope.can(`${alias}.${w("tenant")}`, n.write)}${orShared(ctx.scope.shared(`${alias}.${w("tenant")}`, sqlString(n.type), `${alias}.${w("id")}`, "write"))})`;

  const readable = (alias: string): string =>
    `(${n.service} or ${ctx.scope.can(`${alias}.${w("tenant")}`, n.read)})`;

  const notFound = fail(
    "TASK_NOT_FOUND",
    "no such work item you can edit",
    "P0002",
  );

  // A column of row, or null when the app maps it to null.
  const or = (table: string, row: string, logical: string): string =>
    ctx.has(table, logical) ? `${row}.${c(table, logical)}` : "null";

  // ", <column>" for an insert's column list, when the column exists.
  const also = (table: string, logical: string): string =>
    ctx.has(table, logical) ? `, ${c(table, logical)}` : "";

  // value when the column exists, for lines().
  const present = (
    table: string,
    logical: string,
    value: string,
  ): string | undefined => (ctx.has(table, logical) ? value : undefined);

  // The values of an insert, the present ones of each group on a line.
  const lines = (
    indent: string,
    ...groups: readonly (string | undefined)[][]
  ): string =>
    groups
      .map((group) => group.filter((value) => value !== undefined).join(", "))
      .filter((line) => line !== "")
      .join(`,\n${indent}`);

  // A set clause line of an update, for a column that exists.
  const set = (table: string, logical: string, value: string): string =>
    `,\n        ${c(table, logical)} = ${value}`;

  const touched = (field: string): string =>
    record(
      "task.updated",
      "v_row",
      `, 'fields', jsonb_build_array(${sqlString(field)})`,
    );

  const checklistRow = (alias: string): string =>
    `jsonb_build_object('id', ${alias}.${k("id")}, ${sqlString(e("taskId"))}, ${alias}.${k("item")}, 'title', ${alias}.${k("title")}, 'done', ${alias}.${k("done")}, 'doneAt', ${or("checklist", alias, "doneAt")}, 'doneBy', ${or("checklist", alias, "doneBy")}, 'rank', ${alias}.${k("rank")}, 'createdAt', ${alias}.${k("createdAt")})`;

  const checklist = `
-- Adds a checklist item (checklist_item null) or changes one: title, done,
-- rank. A new item without a rank goes last.
create or replace function ${fn("upsert_task_checklist_item")}(task uuid, checklist_item uuid, attrs jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row ${t("items")};
  v_id uuid := upsert_task_checklist_item.checklist_item;
  v_last text;
  v_done boolean := (upsert_task_checklist_item.attrs ->> 'done')::boolean;
begin
  select * into v_row from ${t("items")} x where x.${w("id")} = upsert_task_checklist_item.task and ${editable("x")} and x.${w("archivedAt")} is null;
  if v_row.${w("id")} is null then
    ${notFound}
  end if;
  begin
    if v_id is null then
      select max(y.${k("rank")}) into v_last from ${t("checklist")} y where y.${k("item")} = v_row.${w("id")};
      insert into ${t("checklist")} (${k("tenant")}, ${k("item")}, ${k("title")}, ${k("done")}${also("checklist", "doneAt")}${also("checklist", "doneBy")}, ${k("rank")}${also("checklist", "createdBy")})
      values (${lines(
        "        ",
        [
          `v_row.${w("tenant")}`,
          `v_row.${w("id")}`,
          "trim(upsert_task_checklist_item.attrs ->> 'title')",
          "coalesce(v_done, false)",
        ],
        [
          present("checklist", "doneAt", "case when v_done then now() end"),
          present(
            "checklist",
            "doneBy",
            "case when v_done then auth.uid() end",
          ),
        ],
        [
          `coalesce(upsert_task_checklist_item.attrs ->> 'rank', ${rankAfter("v_last")})`,
          present("checklist", "createdBy", "auth.uid()"),
        ],
      )})
      returning ${k("id")} into v_id;
    else
      ${requireTouched(
        `update ${t("checklist")} y set
        ${k("title")} = coalesce(trim(upsert_task_checklist_item.attrs ->> 'title'), y.${k("title")}),
        ${k("rank")} = coalesce(upsert_task_checklist_item.attrs ->> 'rank', y.${k("rank")}),
        ${k("done")} = coalesce(v_done, y.${k("done")})${ctx.has("checklist", "doneAt") ? set("checklist", "doneAt", `case when v_done is null then y.${k("doneAt")} when v_done then coalesce(y.${k("doneAt")}, now()) end`) : ""}${ctx.has("checklist", "doneBy") ? set("checklist", "doneBy", `case when v_done is null then y.${k("doneBy")} when v_done then coalesce(y.${k("doneBy")}, auth.uid()) end`) : ""}
      where y.${k("id")} = v_id and y.${k("item")} = v_row.${w("id")};`,
        fail(
          "TASK_CHECKLIST_ITEM_NOT_FOUND",
          "no such checklist item on this work item",
          "P0002",
        ),
        6,
      )}
    end if;
  exception when check_violation or not_null_violation or invalid_text_representation then
    ${fail("TASK_CHECKLIST_ITEM_INVALID", "a checklist item needs a title of 1 to 500 characters and a valid rank", "22023")}
  end;
  ${touched("checklist")}
  return (select ${checklistRow("y")} from ${t("checklist")} y where y.${k("id")} = v_id);
end;
$$;
${userGrant(`${fn("upsert_task_checklist_item")}(uuid, uuid, jsonb)`)}

create or replace function ${fn("delete_task_checklist_item")}(checklist_item uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row ${t("items")};
begin
  select x.* into v_row from ${t("items")} x join ${t("checklist")} y on y.${k("item")} = x.${w("id")}
  where y.${k("id")} = delete_task_checklist_item.checklist_item and ${editable("x")} and x.${w("archivedAt")} is null;
  if v_row.${w("id")} is null then
    return false;
  end if;
  delete from ${t("checklist")} y where y.${k("id")} = delete_task_checklist_item.checklist_item;
  ${touched("checklist")}
  return true;
end;
$$;
${userGrant(`${fn("delete_task_checklist_item")}(uuid)`)}

-- An item's checklist, in rank order.
create or replace function ${fn("list_task_checklist")}(task uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(${checklistRow("y")} order by y.${k("rank")} collate "C", y.${k("id")}), '[]'::jsonb)
  from ${t("checklist")} y where y.${k("item")} = list_task_checklist.task
$$;
${userGrant(`${fn("list_task_checklist")}(uuid)`)}
`;

  const getTask = `
-- One item the caller can read, or null.
create or replace function ${fn("get_task")}(task uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select ${row("x")} from ${t("items")} x where x.${w("id")} = get_task.task
$$;
${userGrant(`${fn("get_task")}(uuid)`)}
`;

  return `${ctx.hasTable("checklist") ? checklist : ""}${getTask}${recurrence(ctx, n, { row, record, editable, notFound, touched })}${watchers(ctx, n, readable)}`;
}

function recurrence(
  ctx: BlockSqlContext,
  n: TaskNames,
  helpers: {
    readonly row: (alias: string) => string;
    readonly record: (type: string, alias: string, extra?: string) => string;
    readonly editable: (alias: string) => string;
    readonly notFound: string;
    readonly touched: (field: string) => string;
  },
): string {
  const rules = recurrenceRules(ctx);

  if (rules === undefined) {
    return "";
  }

  const { fn, t, c, e } = n;
  const w = (column: string): string => c("items", column);
  const k = (column: string): string => c("checklist", column);
  const r = rules.col;
  const item = sqlString(n.type);

  // A column of v_src, or null when the app maps it to null.
  const src = (logical: string): string =>
    ctx.has("items", logical) ? `v_src.${w(logical)}` : "null";

  const anchor = ["dueAt", "endAt", "startAt"]
    .filter((logical) => ctx.has("items", logical))
    .map((logical) => `v_src.${w(logical)}`)
    .join(", ");

  const fields =
    n.extras.length === 0
      ? ""
      : ` || jsonb_build_object('fields', ${columnsObject(
          "v_src",
          n.extras.map((extra) => extra.name),
        )})`;

  return `
-- Makes an item repeat: rrule is an RFC 5545 RRULE starting at the item's
-- due date (now without one) in tzid. A null rrule stops it. Completing the
-- item then creates the next one through repeat_task.
create or replace function ${fn("set_task_recurrence")}(task uuid, rrule text, tzid text default 'UTC')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row ${t("items")};
begin
  select * into v_row from ${t("items")} x where x.${w("id")} = set_task_recurrence.task and ${helpers.editable("x")} and x.${w("archivedAt")} is null;
  if v_row.${w("id")} is null then
    ${helpers.notFound}
  end if;
  if set_task_recurrence.rrule is null then
    delete from ${rules.table} rr where rr.${r("tenant")} = v_row.${w("tenant")} and rr.${r("subjectType")} = ${item} and rr.${r("subjectId")} = v_row.${w("id")}::text;
  else
    -- The reminders block installs the recurrence module, whose rrule_problem
    -- applies the same rules as validateRrule in TypeScript.
    if better_supabase.rrule_problem(set_task_recurrence.rrule) is not null then
      raise exception 'rrule must be an RRULE such as FREQ=WEEKLY;BYDAY=MO: %', better_supabase.rrule_problem(set_task_recurrence.rrule)
        using errcode = '22023', hint = 'TASK_RECURRENCE_INVALID';
    end if;
    if not exists (select 1 from pg_catalog.pg_timezone_names z where z.name = coalesce(set_task_recurrence.tzid, 'UTC')) then
      ${fail("TASK_RECURRENCE_INVALID", "tzid must be an IANA time zone", "22023")}
    end if;
    insert into ${rules.table} (${r("tenant")}, ${r("subjectType")}, ${r("subjectId")}, ${r("dtstart")}, ${r("tzid")}, ${r("rrule")})
    values (v_row.${w("tenant")}, ${item}, v_row.${w("id")}::text, coalesce(v_row.${w("dueAt")}, now()), coalesce(set_task_recurrence.tzid, 'UTC'), better_supabase.rrule_normalize(set_task_recurrence.rrule))
    on conflict (${r("tenant")}, ${r("subjectType")}, ${r("subjectId")})
    do update set ${r("dtstart")} = excluded.${r("dtstart")}, ${r("tzid")} = excluded.${r("tzid")}, ${r("rrule")} = excluded.${r("rrule")};
  end if;
  ${helpers.touched("recurrence")}
  return (select ${helpers.row("x")} -> 'recurrence' from ${t("items")} x where x.${w("id")} = v_row.${w("id")});
end;
$$;
${userGrant(`${fn("set_task_recurrence")}(uuid, text, text)`)}

-- Creates the next item of a repeating item, due at due_at: a copy with its
-- dates shifted, its assignees and an unchecked checklist. The rule moves to
-- the copy. Runs once per item; a second call returns the same copy.
create or replace function ${fn("repeat_task")}(task uuid, due_at timestamptz)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_src ${t("items")};
  v_next jsonb;
  v_id uuid;
  v_shift interval;
begin
  select * into v_src from ${t("items")} x where x.${w("id")} = repeat_task.task for update;
  if v_src.${w("id")} is null then
    ${fail("TASK_NOT_FOUND", "work item not found", "P0002")}
  end if;
  select x.${w("id")} into v_id from ${t("items")} x where x.${w("recursFrom")} = v_src.${w("id")};
  if v_id is not null then
    return (select ${helpers.row("x")} from ${t("items")} x where x.${w("id")} = v_id);
  end if;
  v_shift := coalesce(repeat_task.due_at - coalesce(${anchor}), interval '0');
  v_next := ${n.fn("create_task")}(v_src.${w("tenant")}, jsonb_strip_nulls(jsonb_build_object(
    'title', v_src.${w("title")}, 'body', ${src("body")}, 'parentId', v_src.${w("parent")}, 'teamId', v_src.${w("team")},
    ${sqlString(e("projectId"))}, ${src("project")}, 'priority', v_src.${w("priority")}, 'estimate', ${src("estimate")},
    'startAt', ${src("startAt")} + v_shift, 'endAt', ${src("endAt")} + v_shift, 'dueAt', repeat_task.due_at,
    'pipelineId', v_src.${w("pipeline")}))${fields},
    array(select y.${c("assignees", "user")} from ${t("assignees")} y where y.${c("assignees", "item")} = v_src.${w("id")}));
  v_id := (v_next ->> 'id')::uuid;
  update ${t("items")} x set ${w("recursFrom")} = v_src.${w("id")} where x.${w("id")} = v_id;
${
  ctx.hasTable("checklist")
    ? `  insert into ${t("checklist")} (${k("tenant")}, ${k("item")}, ${k("title")}, ${k("rank")}${ctx.has("checklist", "createdBy") ? `, ${k("createdBy")}` : ""})
  select y.${k("tenant")}, v_id, y.${k("title")}, y.${k("rank")}${ctx.has("checklist", "createdBy") ? `, y.${k("createdBy")}` : ""} from ${t("checklist")} y where y.${k("item")} = v_src.${w("id")};
`
    : ""
}  update ${rules.table} rr set ${r("subjectId")} = v_id::text
  where rr.${r("tenant")} = v_src.${w("tenant")} and rr.${r("subjectType")} = ${item} and rr.${r("subjectId")} = v_src.${w("id")}::text;
  return (select ${helpers.row("x")} from ${t("items")} x where x.${w("id")} = v_id);
end;
$$;
${serviceGrant(`${fn("repeat_task")}(uuid, timestamptz)`)}
`;
}

function watchers(
  ctx: BlockSqlContext,
  n: TaskNames,
  readable: (alias: string) => string,
): string {
  if (!watchable(ctx)) {
    return "";
  }

  const { fn, t, c } = n;
  const w = (column: string): string => c("items", column);
  const notifications = ctx.of("notifications");

  const s = (column: string): string =>
    notifications.col("subscriptions", column);

  const item = sqlString(n.type);

  const tenanted = notifications.has("subscriptions", "tenant")
    ? `\n    and s.${s("tenant")} = x.${w("tenant")}`
    : "";

  return `
-- Watches (all), follows (participating) or ignores an item the caller can
-- read; a null level removes the choice.
create or replace function ${fn("watch_task")}(task uuid, level text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row ${t("items")};
begin
  select * into v_row from ${t("items")} x where x.${w("id")} = watch_task.task and ${readable("x")};
  if v_row.${w("id")} is null then
    ${fail("TASK_NOT_FOUND", "no such work item you can read", "P0002")}
  end if;
  perform ${notifications.fn("set_notification_subscription")}(${item}, v_row.${w("id")}::text, watch_task.level, v_row.${w("tenant")});
  return watch_task.level is not null;
end;
$$;
${userGrant(`${fn("watch_task")}(uuid, text)`)}

-- Who watches (all) or follows (participating) an item: [{ userId, level }].
create or replace function ${fn("list_task_watchers")}(task uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('userId', s.${s("user")}, 'level', s.${s("level")}) order by s.${s("level")}, s.${s("user")}), '[]'::jsonb)
  from ${t("items")} x
  join ${notifications.table("subscriptions")} s on s.${s("subjectType")} = ${item} and s.${s("subjectId")} = x.${w("id")}::text${tenanted}
  where x.${w("id")} = list_task_watchers.task and ${readable("x")} and s.${s("level")} in ('all', 'participating')
$$;
${userGrant(`${fn("list_task_watchers")}(uuid)`)}
`;
}

/** The contract entries for the functions above. */
export function taskExtrasContract(
  ctx: BlockSqlContext,
): readonly BlockSqlContractFunction[] {
  return [
    ...(ctx.hasTable("checklist")
      ? [
          {
            name: "upsert_task_checklist_item",
            args: ["uuid", "uuid", "jsonb"],
            returns: "jsonb",
          },
          {
            name: "delete_task_checklist_item",
            args: ["uuid"],
            returns: "boolean",
          },
          { name: "list_task_checklist", args: ["uuid"], returns: "jsonb" },
        ]
      : []),
    { name: "get_task", args: ["uuid"], returns: "jsonb" },
    ...(recurrenceRules(ctx) === undefined
      ? []
      : [
          {
            name: "set_task_recurrence",
            args: ["uuid", "text", "text"],
            returns: "jsonb",
          },
          {
            name: "repeat_task",
            args: ["uuid", "timestamptz"],
            returns: "jsonb",
          },
        ]),
    ...(watchable(ctx)
      ? [
          { name: "watch_task", args: ["uuid", "text"], returns: "boolean" },
          { name: "list_task_watchers", args: ["uuid"], returns: "jsonb" },
        ]
      : []),
  ];
}
