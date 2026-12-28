import type { BlockSqlContext } from "../context.ts";
import type { MessageTreeParts } from "./ai-chat-message-tree.ts";
import type { AiChatNames } from "./ai-chat.ts";

import { FINAL_RUN_STATES as FINAL } from "../../core/run-state.ts";
import { sqlString } from "../../core/template.ts";
import { loadRecordUnguarded } from "../record-guard.ts";
import {
  insertExtraColumns,
  raise,
  SERVICE_CALLER,
  serviceGrant,
  userGrant,
  writeExtraColumns,
} from "../shared.ts";
import { runUsageAssignments } from "./ai-chat-evidence.ts";
import {
  appendUserMessage,
  messageKey,
  messagePaths,
} from "./ai-chat-message-tree.ts";
import { costMetering, runMetering } from "./ai-chat-metering.ts";
import {
  asText,
  assignments,
  columnOr,
  participatesIn,
  rowJson,
  variableConflict,
  writtenPairs,
} from "./ai-chat-tables.ts";

const FINAL_RUN_STATES = FINAL.map(sqlString).join(", ");

/**
 * The id and kind of a source part `e`: the canonical `source` part, or the AI
 * SDK's `source-url` and `source-document` parts.
 */
const SOURCE_ID = "coalesce(e ->> 'id', e ->> 'sourceId')";

const SOURCE_KIND =
  "case e ->> 'type' when 'source-url' then 'url' when 'source-document' then 'document' else coalesce(e ->> 'sourceType', 'url') end";

function messageJson(
  ctx: BlockSqlContext,
  names: AiChatNames,
  row: string,
  native: string,
  parent: string,
): string {
  const nativeJson = ctx.has("messages", "native")
    ? `case when ${native} then (${columnOr(ctx, "messages", row, "native")})::text end`
    : "null";

  return rowJson(
    ctx,
    "messages",
    row,
    [
      ["id", "id"],
      ...(names.messages.tree ? [["parent_id", "parent"] as const] : []),
      ["author_id", "author"],
      ["role", "role"],
      ["parts", "parts"],
      ["metadata", "metadata", "'{}'::jsonb"],
      ["format", "format", names.messages.native ? "'native'" : "'canonical'"],
    ],
    `${names.messages.tree ? "" : `, 'parent_id', ${parent}`}, 'native', ${nativeJson}, ${[
      "model",
      "status",
      "createdAt",
    ]
      .map(
        (column, index) =>
          `'${["model", "status", "created_at"][index]}', ${columnOr(ctx, "messages", row, column)}`,
      )
      .join(", ")}`,
  );
}

/**
 * The message tree, the reply stream claim and run costs of the `ai-chat`
 * module.
 */
export function aiChatMessages(
  ctx: BlockSqlContext,
  names: AiChatNames,
): string {
  const fn = (name: string): string => ctx.fn(name);
  const { t } = names;
  const ch = names.c.chats;
  const m = names.c.messages;
  const r = names.c.runs;
  const s = names.c.sources;
  const streams = ctx.of("streams");
  const st = (column: string): string => streams.col("streams", column);

  const mode = names.messages;
  const key = mode.id;

  const ownChat = (name: string): string => `
  select * into v_chat from ${t.chats} x where x.${ch.id} = ${name}.chat for update;
  if not found or not (${SERVICE_CALLER} or coalesce(v_chat.${ch.owner} = (select auth.uid()), false) or ${participatesIn(ctx, names, "v_chat", ["editor"])}) then
    ${raise("No chat %", "P0002", "AI_CHAT_NOT_FOUND", `${name}.chat`)}
  end if;`;

  const metering = runMetering(ctx, names);
  const metered = costMetering(ctx, names) !== "";

  const role = (row: string): string =>
    asText(ctx, "messages", `${row}.${m.role}`);

  const runStatus = (row: string): string =>
    asText(ctx, "runs", `${row}.${r.status}`);

  const message = (
    pairs: readonly (readonly [string, string])[],
  ): readonly [string, string] =>
    writtenPairs(ctx, "messages", [
      ...pairs.filter(([column]) => mode.tree || column !== "parent"),
      ...(ctx.owns("messages") || pairs.some(([column]) => column === "status")
        ? []
        : ([
            ["status", ctx.cast("messages", "status", "'complete'")],
          ] as const)),
    ]);

  const [userColumns, userValues] = message([
    ["chat", `\n    v_chat.${ch.id}`],
    ["id", "v_id"],
    ["parent", "v_parent"],
    ["owner", `v_chat.${ch.owner}`],
    ["author", "auth.uid()"],
    ["role", ctx.cast("messages", "role", "'user'")],
    ["parts", "append_ai_user_message.message -> 'parts'"],
    [
      "metadata",
      "\n    case when jsonb_typeof(append_ai_user_message.message -> 'metadata') = 'object' then append_ai_user_message.message -> 'metadata' else '{}'::jsonb end",
    ],
    ...(mode.native ? ([["format", "'native'"]] as const) : []),
  ]);

  const userExtras = insertExtraColumns(
    t.messages,
    names.extras.messages,
    "coalesce(append_ai_user_message.message -> 'fields', '{}'::jsonb)",
  );

  const replyExtras = insertExtraColumns(
    t.messages,
    names.extras.messages,
    "coalesce(upsert_ai_assistant_message.message -> 'fields', '{}'::jsonb)",
  );

  const [replyColumns, replyValues] = message([
    ["chat", `\n    v_chat.${ch.id}`],
    ["id", "v_id"],
    ["parent", key("upsert_ai_assistant_message.parent_id")],
    ["owner", `v_chat.${ch.owner}`],
    ["role", ctx.cast("messages", "role", "v_role")],
    ["parts", "\n    upsert_ai_assistant_message.message -> 'parts'"],
    [
      "metadata",
      "\n    case when jsonb_typeof(upsert_ai_assistant_message.message -> 'metadata') = 'object' then upsert_ai_assistant_message.message -> 'metadata' else '{}'::jsonb end",
    ],
    [
      "format",
      `\n    coalesce(upsert_ai_assistant_message.format, '${mode.native ? "native" : "canonical"}')`,
    ],
    ["native", "upsert_ai_assistant_message.native"],
    ["model", "\n    upsert_ai_assistant_message.model"],
    ["status", ctx.cast("messages", "status", "v_status")],
  ]);

  const [sourceColumns, sourceValues] = writtenPairs(ctx, "sources", [
    ["chat", `v_chat.${ch.id}`],
    ["message", "v_id"],
    ["source", SOURCE_ID],
    ["kind", ctx.cast("sources", "kind", SOURCE_KIND)],
    ["url", "e ->> 'url'"],
    ["title", "e ->> 'title'"],
    ["metadata", "e -> 'providerMetadata'"],
  ]);

  const [runColumns, runValues] = writtenPairs(ctx, "runs", [
    ["tenant", `v_chat.${ch.tenant}`],
    ["chat", `v_chat.${ch.id}`],
    ["owner", `v_chat.${ch.owner}`],
    ["message", key("ai_chat_claim_stream.message_id")],
    ["stream", "ai_chat_claim_stream.stream"],
    ["engine", "coalesce(ai_chat_claim_stream.engine, 'ai-sdk')"],
    ["externalRun", "ai_chat_claim_stream.external_run_id"],
    ["model", `coalesce(ai_chat_claim_stream.model, v_chat.${ch.model})`],
    ...(ctx.owns("runs")
      ? []
      : ([["status", ctx.cast("runs", "status", "'running'")]] as const)),
  ]);

  const serviceOnly = raise(
    "Only the server saves replies",
    "42501",
    "AI_CHAT_FORBIDDEN",
  );

  const completed = ctx.record({
    type: "ai_chat_message.completed",
    payload: `jsonb_build_object('chatId', v_chat.${ch.id}, 'messageId', v_id, 'organizationId', v_chat.${ch.tenant}::text, 'ownerId', v_chat.${ch.owner}, 'model', coalesce(upsert_ai_assistant_message.model, v_chat.${ch.model}), 'status', v_status)`,
    subject: `'ai-chats/' || v_chat.${ch.id}::text`,
    tenant: `v_chat.${ch.tenant}`,
    key: `'ai_chat_message.completed:' || v_chat.${ch.id}::text || ':' || v_id`,
    audit: false,
  });

  const parts: MessageTreeParts = {
    json: (row, native, parent) => messageJson(ctx, names, row, native, parent),
    ownChat,
    role,
    user: [
      `${userColumns}${userExtras.columns}`,
      `${userValues}${userExtras.values}`,
    ],
  };

  return `${messageKey(ctx, names)}${messagePaths(ctx, names, parts)}

${appendUserMessage(ctx, names, parts)}

-- Stores a reply under parent_id (the service role only): an upsert by id, so
-- the server saves once at the end and again after a resumed stream. Copies
-- source parts to ${t.sources}, leaving out a source whose URL is not http or
-- https, and moves the leaf to the reply.
-- native is json: it is stored as sent, in the key order of the model's output.
drop function if exists ${fn("upsert_ai_assistant_message")}(uuid, jsonb, text, text, text, text, jsonb, uuid);
create or replace function ${fn("upsert_ai_assistant_message")}(chat uuid, message jsonb, parent_id text, status text default 'complete', model text default null, format text default 'canonical', native json default null, run uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
${variableConflict(ctx, "messages", "sources", "chats", "runs")}
declare
  v_chat ${t.chats};
  v_id ${mode.idType};
  v_role text := coalesce(upsert_ai_assistant_message.message ->> 'role', 'assistant');
  v_status text := coalesce(upsert_ai_assistant_message.status, 'complete');
  v_created boolean;
begin
  if not ${SERVICE_CALLER} then
    ${serviceOnly}
  end if;
  ${loadRecordUnguarded(`select * into v_chat from ${t.chats} x where x.${ch.id} = upsert_ai_assistant_message.chat for update;`, raise("No chat %", "P0002", "AI_CHAT_NOT_FOUND", "upsert_ai_assistant_message.chat"), "service caller")}
  if nullif(upsert_ai_assistant_message.message ->> 'id', '') is null or v_role = 'user'
    or jsonb_typeof(upsert_ai_assistant_message.message -> 'parts') is distinct from 'array' then
    ${raise("A reply needs an id, a role other than user and parts", "22023", "AI_MESSAGE_INVALID")}
  end if;
  v_id := ${key("upsert_ai_assistant_message.message ->> 'id'")};
  if upsert_ai_assistant_message.parent_id is not null and not exists (
    select 1 from ${t.messages} x where x.${m.chat} = v_chat.${ch.id} and x.${m.id} = ${key("upsert_ai_assistant_message.parent_id")}
  ) then
    ${raise("No message %", "P0002", "AI_MESSAGE_NOT_FOUND", "upsert_ai_assistant_message.parent_id")}
  end if;
  insert into ${t.messages} (${replyColumns}${replyExtras.columns})
  values (${replyValues}${replyExtras.values}
  )
  on conflict (${m.chat}, ${m.id}) do update set
    ${m.parts} = excluded.${m.parts},${assignments(ctx, "messages", [
      ["metadata", () => `excluded.${m.metadata}`],
      ["format", () => `excluded.${m.format}`],
      ["native", () => `excluded.${m.native}`],
      [
        "model",
        () => `coalesce(excluded.${m.model}, ${t.messages}.${m.model})`,
      ],
    ])}
    ${m.status} = excluded.${m.status}
  returning (xmax = 0) into v_created;${writeExtraColumns(t.messages, names.extras.messages, "coalesce(upsert_ai_assistant_message.message -> 'fields', '{}'::jsonb)", `x.${m.chat} = v_chat.${ch.id} and x.${m.id} = v_id`)}
  delete from ${t.sources} x where x.${s.chat} = v_chat.${ch.id} and x.${s.message} = v_id;
  insert into ${t.sources} (${sourceColumns})
  select distinct on (${SOURCE_ID}) ${sourceValues}
  from jsonb_array_elements(upsert_ai_assistant_message.message -> 'parts') e
  where e ->> 'type' in ('source', 'source-url', 'source-document') and nullif(${SOURCE_ID}, '') is not null and ${SOURCE_KIND} in ('url', 'document')
    and (e ->> 'url' ~* '^https?://' or (e ->> 'url' is null and ${SOURCE_KIND} = 'document'))
  order by ${SOURCE_ID};
  update ${t.chats} x set ${ch.leaf} = v_id, ${ch.lastMessageAt} = clock_timestamp(), ${ch.updatedAt} = now() where x.${ch.id} = v_chat.${ch.id};
  if upsert_ai_assistant_message.run is not null then
    update ${t.runs} x set ${r.message} = v_id where x.${r.id} = upsert_ai_assistant_message.run and x.${r.chat} = v_chat.${ch.id};
  end if;
  if v_status = 'complete' then
    ${completed}
  end if;
  perform ${fn("ai_chat_notify")}(v_chat.${ch.id}, v_chat.${ch.owner}, 'message.saved', jsonb_build_object('messageId', v_id), not v_chat.${ch.temporary});
  return jsonb_build_object('message_id', v_id, 'parent_id', upsert_ai_assistant_message.parent_id, 'created', v_created);
end;
$$;
${serviceGrant(`${fn("upsert_ai_assistant_message")}(uuid, jsonb, text, text, text, text, json, uuid)`)}

-- Claims the reply stream of a chat: an atomic compare-and-set on the chat
-- row. claim_ai_chat_stream and the approval continuation call it after their
-- own checks. A live claim of another stream is refused; one whose run ended,
-- whose stream closed or that is older than ${names.staleAfter} is taken over.
-- A second claim of the stream that holds the chat answers the first and
-- records external_run_id when the run has none, so a durable engine can
-- claim from inside its run; stop_requested says a stop was asked for before
-- that claim. A takeover of a run that had not ended cancels
-- that run's stream and returns the run as displaced, so the server can end
-- its writer. It runs as its caller, which is one of this block's definer
-- functions.
create or replace function ${fn("ai_chat_claim_stream")}(chat uuid, stream text, model text default null, message_id text default null, engine text default 'ai-sdk', external_run_id text default null)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_chat ${t.chats};
  v_run ${t.runs};
  v_run_id uuid;
  v_displaced jsonb;
begin
  ${loadRecordUnguarded(`select * into v_chat from ${t.chats} x where x.${ch.id} = ai_chat_claim_stream.chat for update;`, raise("No chat %", "P0002", "AI_CHAT_NOT_FOUND", "ai_chat_claim_stream.chat"), "internal function")}
  if v_chat.${ch.activeStream} is not null then
    select * into v_run from ${t.runs} x where x.${r.id} = v_chat.${ch.activeRun};
    if v_chat.${ch.activeStream} = ai_chat_claim_stream.stream then
      if ai_chat_claim_stream.external_run_id is not null then
        update ${t.runs} x set ${r.externalRun} = ai_chat_claim_stream.external_run_id
        where x.${r.id} = v_chat.${ch.activeRun} and x.${r.externalRun} is null;
      end if;
      return jsonb_build_object('claimed', true, 'stream_id', v_chat.${ch.activeStream}, 'run_id', v_chat.${ch.activeRun})
        || case when ${runStatus("v_run")} = 'cancel_requested' then jsonb_build_object('stop_requested', true) else '{}'::jsonb end;
    end if;
    if v_run.${r.id} is not null
      and ${runStatus("v_run")} in ('queued', 'running', 'cancel_requested')
      and v_run.${r.startedAt} > now() - interval ${sqlString(names.staleAfter)}
      and not exists (
        select 1 from ${streams.table("streams")} so
        where so.${st("id")} = v_chat.${ch.activeStream} and so.${st("closedAt")} is not null
      ) then
      return jsonb_build_object('claimed', false, 'stream_id', v_chat.${ch.activeStream}, 'run_id', v_chat.${ch.activeRun});
    end if;
    update ${t.runs} x set ${r.status} = ${ctx.cast("runs", "status", "'cancelled'")}, ${r.endedAt} = now()
    where x.${r.id} = v_chat.${ch.activeRun} and x.${r.endedAt} is null;
    if found then
      v_displaced := jsonb_build_object('run_id', v_run.${r.id}, 'stream_id', v_chat.${ch.activeStream}, 'engine', v_run.${r.engine}, 'external_run_id', v_run.${r.externalRun});
      perform ${streams.fn("stream_cancel")}(v_chat.${ch.activeStream});
    end if;
  end if;
  insert into ${t.runs} (${runColumns})
  values (${runValues})
  returning ${r.id} into v_run_id;
  update ${t.chats} x set ${ch.activeStream} = ai_chat_claim_stream.stream, ${ch.activeRun} = v_run_id, ${ch.updatedAt} = now()
  where x.${ch.id} = v_chat.${ch.id};
  perform ${fn("ai_chat_notify")}(v_chat.${ch.id}, null, 'stream.started', jsonb_build_object('streamId', ai_chat_claim_stream.stream, 'runId', v_run_id), false);
  return jsonb_build_object('claimed', true, 'stream_id', ai_chat_claim_stream.stream, 'run_id', v_run_id)
    || case when v_displaced is null then '{}'::jsonb else jsonb_build_object('displaced', v_displaced) end;
end;
$$;
revoke execute on function ${fn("ai_chat_claim_stream")}(uuid, text, text, text, text, text) from public, anon, authenticated;

-- Claims the reply stream of a chat (the service role only). Returns
-- { claimed, stream_id, run_id } and, when the claim took over from a run that
-- had not ended, displaced: { run_id, stream_id, engine, external_run_id }.
-- external_run_id is the durable engine's own run id, such as a Workflow
-- SDK run, so stop and resume can reach that run.
drop function if exists ${fn("claim_ai_chat_stream")}(uuid, text, text, text, text);
create or replace function ${fn("claim_ai_chat_stream")}(chat uuid, stream text, model text default null, message_id text default null, engine text default 'ai-sdk', external_run_id text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not ${SERVICE_CALLER} then
    ${serviceOnly}
  end if;
  return ${fn("ai_chat_claim_stream")}(claim_ai_chat_stream.chat, claim_ai_chat_stream.stream, claim_ai_chat_stream.model, claim_ai_chat_stream.message_id, claim_ai_chat_stream.engine, claim_ai_chat_stream.external_run_id);
end;
$$;
${serviceGrant(`${fn("claim_ai_chat_stream")}(uuid, text, text, text, text, text)`)}

-- Ends the claim when the stream finished (the service role only) and
-- records the run's status, usage, gateway generation id and cost. The typed
-- columns (provider, response_model, finish_reason and the token counts) are
-- copied from the usage keys of the same names.
create or replace function ${fn("release_ai_chat_stream")}(chat uuid, stream text, status text default 'completed', usage jsonb default null, generation_id text default null, error text default null, cost_micro_usd bigint default null)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_status text := coalesce(release_ai_chat_stream.status, 'completed');
  v_found boolean := false;${
    metering === ""
      ? ""
      : `
  v_run uuid;
  v_usage jsonb;
  v_owner uuid;
  v_tenant ${ctx.idType};`
  }
begin
  if not ${SERVICE_CALLER} then
    ${serviceOnly}
  end if;
  if v_status not in (${FINAL_RUN_STATES}) then
    ${raise("A run ends completed, failed or cancelled, not %", "22023", "AI_RUN_INVALID", "v_status")}
  end if;
  update ${t.runs} x set
    ${r.status} = ${ctx.cast("runs", "status", "v_status")},
    ${r.usage} = coalesce(release_ai_chat_stream.usage, x.${r.usage}),${assignments(
      ctx,
      "runs",
      [
        [
          "generation",
          () =>
            `coalesce(release_ai_chat_stream.generation_id, x.${r.generation})`,
        ],
        ["error", () => "release_ai_chat_stream.error"],
        [
          "cost",
          () => `coalesce(release_ai_chat_stream.cost_micro_usd, x.${r.cost})`,
        ],
        ...runUsageAssignments(
          "coalesce(release_ai_chat_stream.usage, '{}'::jsonb)",
          "x",
          (column) => ctx.col("runs", column),
        ),
      ],
    )}
    ${r.endedAt} = coalesce(x.${r.endedAt}, now())
  where x.${r.chat} = release_ai_chat_stream.chat and x.${r.stream} = release_ai_chat_stream.stream${
    metering === ""
      ? ";"
      : `
  returning x.${r.id}, x.${r.usage}, x.${r.owner} into v_run, v_usage, v_owner;${metering}`
  }
  update ${t.chats} x set ${ch.activeStream} = null, ${ch.activeRun} = null, ${ch.updatedAt} = now()
  where x.${ch.id} = release_ai_chat_stream.chat and x.${ch.activeStream} = release_ai_chat_stream.stream
  returning true into v_found;
  if coalesce(v_found, false) then
    perform ${fn("ai_chat_notify")}(release_ai_chat_stream.chat, null, 'stream.ended', jsonb_build_object('streamId', release_ai_chat_stream.stream, 'status', v_status), false);
  end if;
  return coalesce(v_found, false);
end;
$$;
${serviceGrant(`${fn("release_ai_chat_stream")}(uuid, text, text, jsonb, text, text, bigint)`)}

-- Asks the active reply to stop: the run turns cancel_requested and the
-- stream's cancel flag is set, which the writer reads on its next append.
-- Returns { stream_id, run_id }, or null when nothing is streaming.
create or replace function ${fn("request_ai_chat_stop")}(chat uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_chat ${t.chats};
begin${ownChat("request_ai_chat_stop")}
  if v_chat.${ch.activeStream} is null then
    return null;
  end if;
  update ${t.runs} x set ${r.status} = ${ctx.cast("runs", "status", "'cancel_requested'")}
  where x.${r.id} = v_chat.${ch.activeRun} and ${runStatus("x")} in ('queued', 'running');
  perform ${streams.fn("stream_cancel")}(v_chat.${ch.activeStream});
  perform ${fn("ai_chat_notify")}(v_chat.${ch.id}, null, 'stream.stopping', jsonb_build_object('streamId', v_chat.${ch.activeStream}), false);
  return jsonb_build_object('stream_id', v_chat.${ch.activeStream}, 'run_id', v_chat.${ch.activeRun});
end;
$$;
${userGrant(`${fn("request_ai_chat_stop")}(uuid)`)}

-- Records the cost the gateway reported later, on the run run or else on the
-- runs of the generation id, and copies the typed usage columns from the usage
-- keys it carries.${metered ? " With the usage block it meters the cost once per run." : ""}
create or replace function ${fn("set_ai_run_cost")}(generation_id text, cost_micro_usd bigint, usage jsonb default null, run uuid default null)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_run ${t.runs};
  v_found boolean := false;${metered ? `\n  v_tenant ${ctx.idType};` : ""}
begin
  if not ${SERVICE_CALLER} then
    ${serviceOnly}
  end if;
  if set_ai_run_cost.cost_micro_usd < 0 then
    ${raise("A cost is not negative", "22023", "AI_RUN_INVALID")}
  end if;
  for v_run in
    update ${t.runs} x set${assignments(
      ctx,
      "runs",
      [
        ["cost", () => "set_ai_run_cost.cost_micro_usd"],
        ...runUsageAssignments(
          "coalesce(set_ai_run_cost.usage, '{}'::jsonb)",
          "x",
          (column) => ctx.col("runs", column),
        ),
      ],
      "      ",
    )}
      ${r.usage} = x.${r.usage} || coalesce(set_ai_run_cost.usage, '{}'::jsonb)
    where case
      when set_ai_run_cost.run is not null then x.${r.id} = set_ai_run_cost.run
      else ${ctx.has("runs", "generation") ? `x.${r.generation} = set_ai_run_cost.generation_id` : "false"}
    end
    returning x.*
  loop
    v_found := true;${costMetering(ctx, names)}
  end loop;
  return v_found;
end;
$$;
${serviceGrant(`${fn("set_ai_run_cost")}(text, bigint, jsonb, uuid)`)}`;
}
