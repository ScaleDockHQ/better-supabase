import type { BlockSqlContext, BlockSqlContractFunction } from "../context.ts";

import { loadRecord, recordGuard } from "../record-guard.ts";
import { fail, lifecycleGrant, SERVICE_CALLER, userGrant } from "../shared.ts";
import { OPERATIONS } from "./permissions-model.ts";

const forbidden = (message: string): string =>
  fail("TASK_FORBIDDEN", message, "42501");

/**
 * Whether `recount_task_needs` keeps `waiting_on`: the relations block and the
 * column. A trigger on `task_blockers` then recounts, so the blocker functions
 * leave the count to it.
 */
function recountsNeeds(ctx: BlockSqlContext): boolean {
  return ctx.installed("relations") && ctx.has("items", "waitingOn");
}

/** Tables for B6: external `task_blockers` and multi-hold `task_holds`. */
export function taskBlockersTablesSql(ctx: BlockSqlContext): string {
  const tc = ctx.colName("items", "tenant");
  const blockers = ctx.table("blockers");
  const holds = ctx.table("holds");
  const bkItem = ctx.col("blockers", "item");
  const hlItem = ctx.col("holds", "item");
  const bkName = ctx.tableName("blockers").name;
  const hlName = ctx.tableName("holds").name;

  return `
create table if not exists ${blockers} (
  id uuid primary key default gen_random_uuid(),
  ${tc} ${ctx.idType} not null,
  ${bkItem} uuid not null,
  kind text not null,
  subject_type text not null,
  subject_id text not null,
  note text,
  created_at timestamptz not null default now(),
  released_at timestamptz
);
alter table ${blockers} enable row level security;
${lifecycleGrant(blockers)}
create index if not exists bsb_${bkName}_tenant_idx on ${blockers} (${tc});
create unique index if not exists bsb_${bkName}_one_open_idx
  on ${blockers} (${bkItem}, kind, subject_type, subject_id)
  where released_at is null;
create index if not exists bsb_${bkName}_subject_idx
  on ${blockers} (subject_type, subject_id)
  where released_at is null;

create table if not exists ${holds} (
  id uuid primary key default gen_random_uuid(),
  ${tc} ${ctx.idType} not null,
  ${hlItem} uuid not null,
  kind text not null,
  reason text,
  held_by uuid,
  held_at timestamptz not null default now(),
  released_at timestamptz,
  created_at timestamptz not null default now()
);
alter table ${holds} enable row level security;
${lifecycleGrant(holds)}
create index if not exists bsb_${hlName}_tenant_idx on ${holds} (${tc});
create unique index if not exists bsb_${hlName}_one_open_per_kind_idx
  on ${holds} (${hlItem}, kind)
  where released_at is null;
`;
}

/**
 * Functions for B6: `add_task_blocker`, `release_task_blocker`,
 * `release_task_blockers`.
 */
export function taskBlockersFunctionsSql(ctx: BlockSqlContext): string {
  const fn = (name: string): string => ctx.fn(name);
  const fnShort = (name: string): string => ctx.fnName(name);
  const tc = ctx.colName("items", "tenant");
  const blockers = ctx.table("blockers");
  const bkItem = ctx.col("blockers", "item");
  const items = ctx.table("items");
  const c = (name: string): string => ctx.col("items", name);
  const write = ctx.permission("write", OPERATIONS["tasks.write"]);
  const hasWaiting = ctx.has("items", "waitingOn");
  const recounts = recountsNeeds(ctx);

  return `
-- Adds an external blocker on a task; one open row per (task, kind, subject),
-- so a repeat returns the same blocker id (B6).
create or replace function ${fn("add_task_blocker")}(
  task uuid,
  kind text,
  subject_type text,
  subject_id text,
  note text default null
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_tenant ${ctx.idType};
  v_title text;
  v_id uuid;
begin
  ${loadRecord(
    `select x.${c("tenant")}, x.${c("title")} into v_tenant, v_title from ${items} x where x.${c("id")} = ${fnShort("add_task_blocker")}.task for update;`,
    fail("TASKS_NOT_FOUND", "task not found", "P0002"),
    recordGuard({
      scope: ctx.scope,
      tenant: "v_tenant",
      read: ctx.permission("read", OPERATIONS["tasks.read"]),
      write,
      missing: fail("TASKS_NOT_FOUND", "task not found", "P0002"),
      forbidden: forbidden("not allowed to block tasks"),
      service: SERVICE_CALLER,
    }),
  )}
  select id into v_id
    from ${blockers}
    where ${bkItem} = ${fnShort("add_task_blocker")}.task
      and kind = ${fnShort("add_task_blocker")}.kind
      and subject_type = ${fnShort("add_task_blocker")}.subject_type
      and subject_id = ${fnShort("add_task_blocker")}.subject_id
      and released_at is null;
  if found then
    return v_id;
  end if;
  insert into ${blockers} (${tc}, ${bkItem}, kind, subject_type, subject_id, note)
  values (v_tenant, ${fnShort("add_task_blocker")}.task, ${fnShort("add_task_blocker")}.kind, ${fnShort("add_task_blocker")}.subject_type, ${fnShort("add_task_blocker")}.subject_id, ${fnShort("add_task_blocker")}.note)
  returning id into v_id;
  ${
    hasWaiting && !recounts
      ? `update ${items} set ${c("waitingOn")} = coalesce(${c("waitingOn")}, 0) + 1 where ${c("id")} = ${fnShort("add_task_blocker")}.task;`
      : ""
  }
  ${ctx.record({
    type: "task.blocker_added",
    payload: `jsonb_build_object('organizationId', v_tenant, 'taskId', ${fnShort("add_task_blocker")}.task, 'title', v_title, 'actorId', auth.uid(), 'actorKind', 'user', 'actorName', null, 'blockerId', v_id, 'kind', ${fnShort("add_task_blocker")}.kind, 'subjectType', ${fnShort("add_task_blocker")}.subject_type, 'subjectId', ${fnShort("add_task_blocker")}.subject_id)`,
    subject: `'tasks/' || ${fnShort("add_task_blocker")}.task::text`,
    tenant: "v_tenant",
    key: `'task.blocker_added:' || v_id::text`,
    audit: false,
  })}
  return v_id;
end;
$$;
${userGrant(`${fn("add_task_blocker")}(uuid, text, text, text, text)`)}

-- Releases one external blocker and emits task.unblocked when the last clears (B6).
create or replace function ${fn("release_task_blocker")}(blocker uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row record;
  v_title text;
${recounts ? "" : "  v_remaining integer := 0;\n"}begin
  ${loadRecord(
    `select id, ${tc}, ${bkItem} as item_id, kind, subject_type, subject_id
    into v_row
    from ${blockers}
    where id = ${fnShort("release_task_blocker")}.blocker and released_at is null
    for update;`,
    "return false;",
    recordGuard({
      scope: ctx.scope,
      tenant: `v_row.${tc}`,
      read: ctx.permission("read", OPERATIONS["tasks.read"]),
      write,
      missing: "return false;",
      forbidden: forbidden("not allowed to release task blockers"),
      service: SERVICE_CALLER,
    }),
  )}
  select x.${c("title")} into v_title from ${items} x where x.${c("id")} = v_row.item_id;
  update ${blockers} set released_at = now() where id = v_row.id;
  ${
    recounts
      ? ""
      : hasWaiting
        ? `update ${items} set ${c("waitingOn")} = greatest(coalesce(${c("waitingOn")}, 0) - 1, 0) where ${c("id")} = v_row.item_id returning ${c("waitingOn")} into v_remaining;`
        : `select count(*)::integer into v_remaining from ${blockers} where ${bkItem} = v_row.item_id and released_at is null;`
  }
  ${ctx.record({
    type: "task.blocker_released",
    payload: `jsonb_build_object('organizationId', v_row.${tc}, 'taskId', v_row.item_id, 'title', v_title, 'actorId', auth.uid(), 'actorKind', 'user', 'actorName', null, 'blockerId', v_row.id, 'kind', v_row.kind, 'subjectType', v_row.subject_type, 'subjectId', v_row.subject_id)`,
    subject: `'tasks/' || v_row.item_id::text`,
    tenant: `v_row.${tc}`,
    key: `'task.blocker_released:' || v_row.id::text`,
    audit: false,
  })}
  ${
    recounts
      ? ""
      : `if v_remaining = 0 then
    ${ctx.record({
      type: "task.unblocked",
      payload: `jsonb_build_object('organizationId', v_row.${tc}, 'taskId', v_row.item_id, 'title', v_title, 'actorId', auth.uid(), 'actorKind', 'user', 'actorName', null, 'subjectType', v_row.subject_type, 'subjectId', v_row.subject_id, 'waitingOn', 0)`,
      subject: `'tasks/' || v_row.item_id::text`,
      tenant: `v_row.${tc}`,
      key: `'task.unblocked:' || v_row.item_id::text || ':' || v_row.id::text`,
      audit: false,
    })}
  end if;`
  }
  return true;
end;
$$;
${userGrant(`${fn("release_task_blocker")}(uuid)`)}

-- Releases every open external blocker referencing a subject (B6).
create or replace function ${fn("release_task_blockers")}(subject_type text, subject_id text)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_id uuid;
  v_count integer := 0;
begin
  for v_id in
    select id from ${blockers}
    where subject_type = ${fnShort("release_task_blockers")}.subject_type
      and subject_id = ${fnShort("release_task_blockers")}.subject_id
      and released_at is null
  loop
    if ${fn("release_task_blocker")}(v_id) then
      v_count := v_count + 1;
    end if;
  end loop;
  return v_count;
end;
$$;
${userGrant(`${fn("release_task_blockers")}(text, text)`)}
`;
}

/** Contract entries for B6 task blocker functions. */
export const TASK_BLOCKERS_CONTRACT: readonly BlockSqlContractFunction[] = [
  {
    name: "add_task_blocker",
    args: ["uuid", "text", "text", "text", "text"],
    returns: "uuid",
  },
  { name: "release_task_blocker", args: ["uuid"], returns: "boolean" },
  { name: "release_task_blockers", args: ["text", "text"], returns: "integer" },
];
