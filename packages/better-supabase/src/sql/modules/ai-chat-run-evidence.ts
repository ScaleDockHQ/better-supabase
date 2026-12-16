import type { BlockSqlContext } from "../context.ts";
import type { AiChatNames } from "./ai-chat.ts";

import { policy as makePolicy, renderPolicy } from "../policy.ts";
import { loadRecordUnguarded } from "../record-guard.ts";
import {
  lockTable,
  pageSize,
  raise,
  SERVICE_CALLER,
  serviceGrant,
  userGrant,
} from "../shared.ts";
import {
  AI_RUN_ACTOR_KINDS,
  assignments,
  columnOr,
  rowJson,
  variableConflict,
  writtenPairs,
} from "./ai-chat-tables.ts";

/** The logical columns of `ai_run_events`. */
export const RUN_EVENTS = {
  id: "id",
  run: "run_id",
  tenant: "tenant_id",
  chat: "chat_id",
  owner: "owner_id",
  seq: "seq",
  kind: "kind",
  key: "event_key",
  agent: "agent_id",
  tool: "tool",
  toolCall: "tool_call_id",
  payload: "payload",
  createdAt: "created_at",
} as const;

/** The logical columns of `ai_run_handoffs`. */
export const HANDOFFS = {
  id: "id",
  run: "run_id",
  tenant: "tenant_id",
  owner: "owner_id",
  from: "from_agent_id",
  to: "to_agent_id",
  reason: "reason",
  metadata: "metadata",
  createdAt: "created_at",
} as const;

const EVENT_KIND = "^[a-z][a-z0-9_.-]{0,99}$";

const serviceOnly = raise(
  "Only the server records this",
  "42501",
  "AI_CHAT_FORBIDDEN",
);

/**
 * `, 'agent_name', ...` for a run's json: the name of the agent in the agents
 * catalog whose id the run's `agent_id` holds, in the run's tenant. Empty
 * without the agents block or the columns it reads.
 */
export function runAgentName(ctx: BlockSqlContext, row: string): string {
  if (
    !ctx.has("runs", "agent") ||
    !ctx.has("runs", "tenant") ||
    !ctx.installed("agents") ||
    ctx.of("agents").mode === "custom"
  ) {
    return "";
  }

  const agents = ctx.of("agents");
  const g = (column: string): string => agents.col("agents", column);

  const agent = `${row}.${ctx.col("runs", "agent")}`;

  // The cast stays behind the pattern, so an agent id that is no uuid names
  // no agent, and the agents' key serves the lookup.
  return `, 'agent_name', (select ag.${g("name")} from ${agents.table("agents")} ag where ag.${g("id")} = (case when ${agent} ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then ${agent}::uuid end) and ag.${g("tenant")} = ${row}.${ctx.col("runs", "tenant")})`;
}

/** `jsonb_build_object` of an `ai_run_events` row. */
function eventJson(ctx: BlockSqlContext, row: string): string {
  return rowJson(ctx, "events", row, [
    ["id", "id"],
    ["run_id", "run"],
    ["chat_id", "chat"],
    ["seq", "seq"],
    ["kind", "kind"],
    ["event_key", "key"],
    ["agent_id", "agent"],
    ["tool", "tool"],
    ["tool_call_id", "toolCall"],
    ["payload", "payload"],
    ["created_at", "createdAt"],
  ]);
}

/** `jsonb_build_object` of an `ai_run_handoffs` row. */
function handoffJson(ctx: BlockSqlContext, row: string): string {
  return rowJson(ctx, "handoffs", row, [
    ["id", "id"],
    ["run_id", "run"],
    ["from_agent_id", "from"],
    ["to_agent_id", "to"],
    ["reason", "reason"],
    ["metadata", "metadata", "'{}'::jsonb"],
    ["created_at", "createdAt"],
  ]);
}

/**
 * `ai_run_events`, the ordered evidence of what a run did, and
 * `ai_run_handoffs`, the agent to agent handoffs within a run.
 */
export function runEvidenceTables(
  ctx: BlockSqlContext,
  names: AiChatNames,
): string {
  const { t } = names;
  const r = names.c.runs;
  const ch = names.c.chats;
  const e = names.c.events;
  const h = names.c.handoffs;

  const opt =
    (table: string) =>
    (column: string, definition: (name: string) => string): string =>
      ctx.has(table, column)
        ? `\n  ${ctx.col(table, column)} ${definition(ctx.col(table, column))},`
        : "";

  const eOpt = opt("events");
  const hOpt = opt("handoffs");

  const index = (
    table: string,
    column: string,
    name: string,
    columns: () => string,
  ): string =>
    ctx.has(table, column)
      ? `\ncreate index if not exists ${name} on ${ctx.table(table)} (${columns()});`
      : "";

  return `-- What a run did, in order: tool calls, their results, errors, status
-- changes and handoffs, one row per event with a sequence per run. Only the
-- server records events; event_key makes a retried record a no-op.
create table if not exists ${t.events} (
  ${e.id} uuid primary key default gen_random_uuid(),
  ${e.run} uuid not null references ${t.runs} (${r.id}) on delete cascade,${eOpt("tenant", () => ctx.idType)}${eOpt("chat", () => `uuid references ${t.chats} (${ch.id}) on delete set null`)}
  ${e.owner} uuid not null,
  ${e.seq} integer not null check (${e.seq} > 0),
  ${e.kind} text not null check (${e.kind} ~ '${EVENT_KIND}'),${eOpt("key", (name) => `text check (length(${name}) between 1 and 200)`)}${eOpt("agent", (name) => `text check (length(${name}) <= 200)`)}${eOpt("tool", (name) => `text check (length(${name}) <= 200)`)}${eOpt("toolCall", (name) => `text check (length(${name}) <= 200)`)}
  ${e.payload} jsonb not null default '{}' check (jsonb_typeof(${e.payload}) = 'object'),
  ${e.createdAt} timestamptz not null default now(),
  unique (${e.run}, ${e.seq})
);${ctx.has("events", "key") ? `\ncreate unique index if not exists ai_run_events_key_idx on ${t.events} (${e.run}, ${e.key}) where ${e.key} is not null;` : ""}
create index if not exists ai_run_events_owner_idx on ${t.events} (${e.owner});${index("events", "tenant", "ai_run_events_tenant_idx", () => `${e.tenant}, ${e.createdAt} desc`)}${index("events", "chat", "ai_run_events_chat_idx", () => e.chat)}${index("events", "toolCall", "ai_run_events_tool_call_idx", () => `${e.run}, ${e.toolCall}`)}
${lockTable(t.events)}
grant select on ${t.events} to authenticated;
${renderPolicy(makePolicy({ table: t.events, name: ctx.naming.rename("ai_run_events_owner_read"), command: "select", roles: ["authenticated"], using: `${e.owner} = (select auth.uid())` }), { target: t.events })}

-- An agent handing a run over to another agent. record_ai_run_handoff also
-- records a handoff event, so the handoff has its place in the run's order.
create table if not exists ${t.handoffs} (
  ${h.id} uuid primary key default gen_random_uuid(),
  ${h.run} uuid not null references ${t.runs} (${r.id}) on delete cascade,${hOpt("tenant", () => ctx.idType)}
  ${h.owner} uuid not null,${hOpt("from", (name) => `text check (length(${name}) <= 200)`)}
  ${h.to} text not null check (length(${h.to}) between 1 and 200),${hOpt("reason", (name) => `text check (length(${name}) <= 2000)`)}${hOpt("metadata", (name) => `jsonb not null default '{}' check (jsonb_typeof(${name}) = 'object')`)}
  ${h.createdAt} timestamptz not null default now()
);
create index if not exists ai_run_handoffs_run_idx on ${t.handoffs} (${h.run}, ${h.createdAt});
create index if not exists ai_run_handoffs_owner_idx on ${t.handoffs} (${h.owner});${index("handoffs", "tenant", "ai_run_handoffs_tenant_idx", () => `${h.tenant}, ${h.createdAt} desc`)}
${lockTable(t.handoffs)}
grant select on ${t.handoffs} to authenticated;
${renderPolicy(makePolicy({ table: t.handoffs, name: ctx.naming.rename("ai_run_handoffs_owner_read"), command: "select", roles: ["authenticated"], using: `${h.owner} = (select auth.uid())` }), { target: t.handoffs })}`;
}

/**
 * `update_ai_run` (parent run, actor and agent), and recording and listing run
 * events and handoffs.
 */
export function runEvidenceFunctions(
  ctx: BlockSqlContext,
  names: AiChatNames,
): string {
  const fn = (name: string): string => ctx.fn(name);
  const { t } = names;
  const r = names.c.runs;
  const e = names.c.events;
  const h = names.c.handoffs;
  const ch = names.c.chats;

  const noRun = (arg: string): string =>
    raise("No run %", "P0002", "AI_RUN_NOT_FOUND", arg);

  const readable = (row: string): string => `(
    ${SERVICE_CALLER}
    or ${row}.${r.owner} = (select auth.uid())
    or (${row}.${r.chat} is not null and ${fn("ai_chat_can_read")}(${row}.${r.chat}))
  )`;

  const runTenant = ctx.has("runs", "tenant")
    ? `v_run.${r.tenant}`
    : `(select c.${ch.tenant} from ${t.chats} c where c.${ch.id} = v_run.${r.chat})`;

  const field = (key: string): string => `update_ai_run.fields ->> '${key}'`;
  const has = (key: string): string => `update_ai_run.fields ? '${key}'`;

  const parentCheck = ctx.has("runs", "parent")
    ? `
  if ${field("parent_run_id")} is not null then
    ${loadRecordUnguarded(`select * into v_parent from ${t.runs} x where x.${r.id} = (${field("parent_run_id")})::uuid;`, noRun(field("parent_run_id")), "guard in function", 4)}${
      ctx.has("runs", "tenant")
        ? `
    if v_parent.${r.tenant} is distinct from v_run.${r.tenant} then
      ${raise("A parent run belongs to the run's organization", "22023", "AI_RUN_INVALID")}
    end if;`
        : ""
    }
    if exists (
      with recursive up (id, parent, depth) as (
        select v_parent.${r.id}, v_parent.${r.parent}, 1
        union all
        select x.${r.id}, x.${r.parent}, up.depth + 1
        from ${t.runs} x join up on x.${r.id} = up.parent
        where up.depth < 100
      )
      select 1 from up where up.id = v_run.${r.id}
    ) then
      ${raise("A run can't be its own ancestor", "22023", "AI_RUN_INVALID")}
    end if;
  end if;`
    : "";

  const actorCheck = ctx.has("runs", "actorKind")
    ? `
  if ${field("actor_kind")} is not null and ${field("actor_kind")} not in (${AI_RUN_ACTOR_KINDS.map((kind) => `'${kind}'`).join(", ")}) then
    ${raise("An actor kind is user, agent, service, workflow or schedule, not %", "22023", "AI_RUN_INVALID", field("actor_kind"))}
  end if;`
    : "";

  const set = (
    column: string,
    key: string,
    cast = "",
  ): readonly [string, () => string] => [
    column,
    () =>
      `case when ${has(key)} then (${field(key)})${cast} else x.${ctx.col("runs", column)} end`,
  ];

  const [eventColumns, eventValues] = writtenPairs(ctx, "events", [
    ["run", `\n    v_run.${r.id}`],
    ["tenant", runTenant],
    ["chat", `v_run.${r.chat}`],
    ["owner", `v_run.${r.owner}`],
    ["seq", "v_seq"],
    ["kind", "v_kind"],
    ["key", "\n    record_ai_run_event.event ->> 'key'"],
    ["agent", "record_ai_run_event.event ->> 'agent_id'"],
    ["tool", "record_ai_run_event.event ->> 'tool'"],
    ["toolCall", "record_ai_run_event.event ->> 'tool_call_id'"],
    ["payload", "\n    v_payload"],
  ]);

  const handoffField = (key: string): string =>
    `record_ai_run_handoff.handoff ->> '${key}'`;

  const from = `coalesce(${handoffField("from_agent_id")}, ${columnOr(ctx, "runs", "v_run", "agent")})`;

  const [handoffColumns, handoffValues] = writtenPairs(ctx, "handoffs", [
    ["run", `\n    v_run.${r.id}`],
    ["tenant", runTenant],
    ["owner", `v_run.${r.owner}`],
    ["from", "v_from"],
    ["to", `\n    ${handoffField("to_agent_id")}`],
    ["reason", handoffField("reason")],
    ["metadata", "v_metadata"],
  ]);

  const keyedRetry = ctx.has("events", "key")
    ? `
  if record_ai_run_event.event ->> 'key' is not null then
    select * into v_row from ${t.events} x where x.${e.run} = v_run.${r.id} and x.${e.key} = record_ai_run_event.event ->> 'key';
    if found then
      return ${eventJson(ctx, "v_row")};
    end if;
  end if;`
    : "";

  return `-- Sets a run's parent run (a run an agent started from another), who started
-- it (actor_kind and actor_id) and the agent that runs it (agent_id), the
-- service role only. A key left out of fields keeps its value; null clears it.
create or replace function ${fn("update_ai_run")}(run uuid, fields jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
${variableConflict(ctx, "runs")}
declare
  v_run ${t.runs};${ctx.has("runs", "parent") ? `\n  v_parent ${t.runs};` : ""}
begin
  if not ${SERVICE_CALLER} then
    ${serviceOnly}
  end if;
  ${loadRecordUnguarded(`select * into v_run from ${t.runs} x where x.${r.id} = update_ai_run.run for update;`, noRun("update_ai_run.run"), "service caller")}
  if jsonb_typeof(update_ai_run.fields) is distinct from 'object' then
    ${raise("fields must be an object", "22023", "AI_RUN_INVALID")}
  end if;${parentCheck}${actorCheck}
  update ${t.runs} x set${assignments(ctx, "runs", [
    set("parent", "parent_run_id", "::uuid"),
    set("actorKind", "actor_kind"),
    set("actor", "actor_id"),
    set("agent", "agent_id"),
  ])}
    ${r.id} = x.${r.id}
  where x.${r.id} = v_run.${r.id}
  returning * into v_run;
  return jsonb_build_object('id', v_run.${r.id}, 'parent_run_id', ${columnOr(ctx, "runs", "v_run", "parent")}, 'actor_kind', ${columnOr(ctx, "runs", "v_run", "actorKind")}, 'actor_id', ${columnOr(ctx, "runs", "v_run", "actor")}, 'agent_id', ${columnOr(ctx, "runs", "v_run", "agent")});
end;
$$;
${serviceGrant(`${fn("update_ai_run")}(uuid, jsonb)`)}

-- Appends one event to a run (the service role only). event holds kind (such
-- as tool_call, tool_result, error, status or handoff), payload, and
-- optionally key, agent_id, tool and tool_call_id. The event gets the run's
-- next sequence; a retry with the same key returns the stored event.
create or replace function ${fn("record_ai_run_event")}(run uuid, event jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
${variableConflict(ctx, "events")}
declare
  v_run ${t.runs};
  v_row ${t.events};
  v_seq integer;
  v_kind text := record_ai_run_event.event ->> 'kind';
  v_payload jsonb := coalesce(record_ai_run_event.event -> 'payload', '{}'::jsonb);
begin
  if not ${SERVICE_CALLER} then
    ${serviceOnly}
  end if;
  -- The lock on the run orders its events.
  ${loadRecordUnguarded(`select * into v_run from ${t.runs} x where x.${r.id} = record_ai_run_event.run for update;`, noRun("record_ai_run_event.run"), "service caller")}
  if v_kind is null or v_kind !~ '${EVENT_KIND}' or jsonb_typeof(v_payload) <> 'object' then
    ${raise("An event needs a lowercase kind and an object payload", "22023", "AI_RUN_EVENT_INVALID")}
  end if;${keyedRetry}
  select coalesce(max(x.${e.seq}), 0) + 1 into v_seq from ${t.events} x where x.${e.run} = v_run.${r.id};
  insert into ${t.events} (${eventColumns})
  values (${eventValues}
  )
  returning * into v_row;
  if v_run.${r.chat} is not null then
    perform ${fn("ai_chat_notify")}(v_run.${r.chat}, null, 'run.event', jsonb_build_object('runId', v_run.${r.id}, 'seq', v_row.${e.seq}, 'kind', v_row.${e.kind}), false);
  end if;
  return ${eventJson(ctx, "v_row")};
end;
$$;
${serviceGrant(`${fn("record_ai_run_event")}(uuid, jsonb)`)}

-- A run's events in sequence order, after the sequence after (exclusive),
-- at most size (200 by default, 1000 at most).
create or replace function ${fn("list_ai_run_events")}(run uuid, after integer default null, size integer default 200)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_run ${t.runs};
begin
  select * into v_run from ${t.runs} x where x.${r.id} = list_ai_run_events.run;
  if not found or not ${readable("v_run")} then
    ${noRun("list_ai_run_events.run")}
  end if;
  return (
    select coalesce(jsonb_agg(${eventJson(ctx, "y")} order by y.${e.seq}), '[]'::jsonb)
    from (
      select * from ${t.events} x
      where x.${e.run} = v_run.${r.id}
        and (list_ai_run_events.after is null or x.${e.seq} > list_ai_run_events.after)
      order by x.${e.seq}
      limit ${pageSize("list_ai_run_events.size", 200, 1000)}
    ) y
  );
end;
$$;
${userGrant(`${fn("list_ai_run_events")}(uuid, integer, integer)`)}

-- Records that the run's agent handed it to another agent (the service role
-- only): handoff holds to_agent_id, and optionally from_agent_id (the run's
-- agent by default), reason and metadata. The run's agent becomes the target,
-- and a handoff event takes the next sequence.
create or replace function ${fn("record_ai_run_handoff")}(run uuid, handoff jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
${variableConflict(ctx, "handoffs")}
declare
  v_run ${t.runs};
  v_row ${t.handoffs};
  v_from text;
  v_metadata jsonb := coalesce(record_ai_run_handoff.handoff -> 'metadata', '{}'::jsonb);
begin
  if not ${SERVICE_CALLER} then
    ${serviceOnly}
  end if;
  ${loadRecordUnguarded(`select * into v_run from ${t.runs} x where x.${r.id} = record_ai_run_handoff.run;`, noRun("record_ai_run_handoff.run"), "service caller")}
  v_from := ${from};
  if nullif(${handoffField("to_agent_id")}, '') is null or jsonb_typeof(v_metadata) <> 'object'
    or ${handoffField("to_agent_id")} is not distinct from v_from then
    ${raise("A handoff needs a to_agent_id other than the agent handing over, and an object metadata", "22023", "AI_RUN_HANDOFF_INVALID")}
  end if;
  insert into ${t.handoffs} (${handoffColumns})
  values (${handoffValues}
  )
  returning * into v_row;${
    ctx.has("runs", "agent")
      ? `
  update ${t.runs} x set ${r.agent} = v_row.${h.to} where x.${r.id} = v_run.${r.id};`
      : ""
  }
  perform ${fn("record_ai_run_event")}(v_run.${r.id}, jsonb_build_object(
    'kind', 'handoff', 'agent_id', v_from,
    'payload', jsonb_build_object('handoffId', v_row.${h.id}, 'fromAgentId', v_from, 'toAgentId', v_row.${h.to})
  ));
  return ${handoffJson(ctx, "v_row")};
end;
$$;
${serviceGrant(`${fn("record_ai_run_handoff")}(uuid, jsonb)`)}

-- A run's handoffs, oldest first.
create or replace function ${fn("list_ai_run_handoffs")}(run uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_run ${t.runs};
begin
  select * into v_run from ${t.runs} x where x.${r.id} = list_ai_run_handoffs.run;
  if not found or not ${readable("v_run")} then
    ${noRun("list_ai_run_handoffs.run")}
  end if;
  return (
    select coalesce(jsonb_agg(${handoffJson(ctx, "x")} order by x.${h.createdAt}, x.${h.id}), '[]'::jsonb)
    from ${t.handoffs} x where x.${h.run} = v_run.${r.id}
  );
end;
$$;
${userGrant(`${fn("list_ai_run_handoffs")}(uuid)`)}`;
}
