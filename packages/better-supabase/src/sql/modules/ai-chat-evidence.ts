import type { BlockSqlContext } from "../context.ts";
import type { AiChatNames } from "./ai-chat.ts";

import { sqlIdent, sqlString } from "../../core/template.ts";
import { raise, SERVICE_CALLER, serviceGrant } from "../shared.ts";

/**
 * The typed run columns `release_ai_chat_stream` and `set_ai_run_cost` fill
 * from a run's `usage` object, by logical column and usage key. The token keys
 * follow the OpenTelemetry `gen_ai.usage.*` attributes (`TokenUsage` in
 * `better-supabase/ai-sdk`).
 */
export const RUN_TOKEN_KEYS = [
  ["inputTokens", "inputTokens"],
  ["outputTokens", "outputTokens"],
  ["cacheReadTokens", "cacheReadTokens"],
  ["cacheWriteTokens", "cacheWriteTokens"],
  ["reasoningTokens", "reasoningTokens"],
] as const;

const RUN_TEXT_KEYS = [
  ["provider", "provider"],
  ["responseModel", "responseModel"],
  ["finishReason", "finishReason"],
] as const;

/** `usage -> key` as a non-negative bigint, or null when it is not a number. */
export function usageCount(usage: string, key: string): string {
  return `case when jsonb_typeof(${usage} -> ${sqlString(key)}) = 'number' then greatest(round((${usage} ->> ${sqlString(key)})::numeric), 0)::bigint end`;
}

/** `usage ->> key`, or null when it is not a non-empty string of at most 200. */
function usageText(usage: string, key: string): string {
  return `case when jsonb_typeof(${usage} -> ${sqlString(key)}) = 'string' and length(${usage} ->> ${sqlString(key)}) between 1 and 200 then ${usage} ->> ${sqlString(key)} end`;
}

/**
 * The `[column, value]` pairs of an update's set list that copy the typed usage
 * columns from `usage`, keeping the stored value (`row.column`) where `usage`
 * lacks the key. Only the columns the runs table has.
 */
export function runUsageAssignments(
  usage: string,
  row: string,
  col: (column: string) => string,
): readonly (readonly [string, () => string])[] {
  return [
    ...RUN_TOKEN_KEYS.map(
      ([column, key]) =>
        [
          column,
          () => `coalesce(${usageCount(usage, key)}, ${row}.${col(column)})`,
        ] as const,
    ),
    ...RUN_TEXT_KEYS.map(
      ([column, key]) =>
        [
          column,
          () => `coalesce(${usageText(usage, key)}, ${row}.${col(column)})`,
        ] as const,
    ),
  ];
}

/**
 * The trigger that fills `tenant_id` from the chat on insert into `ai_runs`
 * (`table: "runs"`) or `ai_tool_approvals` (`table: "approvals"`), so the row
 * keeps its tenant after the chat is deleted and a writer that leaves the
 * column out (the service role, an app's own insert) still lands in the
 * tenant's usage and purge. Empty when the table has no tenant column.
 */
export function chatTenantTrigger(
  ctx: BlockSqlContext,
  names: AiChatNames,
  table: "runs" | "approvals",
): string {
  if (!ctx.has(table, "tenant")) {
    return "";
  }

  const runs = table === "runs";
  const ch = names.c.chats;
  const target = runs ? names.t.runs : names.t.approvals;
  const c = runs ? names.c.runs : names.c.approvals;

  const fn = ctx.fn(
    runs ? "fill_ai_run_tenant" : "fill_ai_tool_approval_tenant",
  );

  const trigger = ctx.trigger(
    runs ? "ai_runs_tenant" : "ai_tool_approvals_tenant",
  );

  return `
-- ${runs ? "A run" : "An approval"} keeps the tenant of its chat, so it stays attributable (and the
-- tenant purge reaches it) after the chat is deleted. Only the service role and
-- the block's own functions write the table, so the trigger runs as the caller.
create or replace function ${fn}()
returns trigger
language plpgsql
security invoker
set search_path = ''
as $$
begin
  if new.${c.tenant} is null and new.${c.chat} is not null then
    select x.${ch.tenant} into new.${c.tenant} from ${names.t.chats} x where x.${ch.id} = new.${c.chat};
  end if;
  return new;
end;
$$;
revoke execute on function ${fn}() from public, anon, authenticated;
drop trigger if exists ${trigger} on ${target};
create trigger ${trigger} before insert on ${target}
  for each row execute function ${fn}();`;
}

/**
 * `purge_ai_moderation_events(batch)`: deletes moderation events older than
 * `options.moderationRetention`, at most `batch` per call, skipping tenants
 * under a legal hold. The service role only.
 */
export function moderationPurge(
  ctx: BlockSqlContext,
  names: AiChatNames,
): string {
  const fn = ctx.fn("purge_ai_moderation_events");
  const md = names.c.moderation;

  return `-- Deletes moderation events older than ${names.moderationRetention}
-- (options.moderationRetention), at most batch per call, and returns how many.
create or replace function ${fn}(batch integer default 1000)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_count integer;
begin
  if not ${SERVICE_CALLER} then
    ${raise("Only the server purges moderation events", "42501", "AI_CHAT_FORBIDDEN")}
  end if;
  with doomed as (
    select x.${md.id} from ${names.t.moderation} x
    where x.${md.createdAt} < now() - interval ${sqlString(names.moderationRetention)}
      and not ${ctx.held("ai_moderation_events", `x.${md.tenant}`)}
    limit greatest(coalesce(purge_ai_moderation_events.batch, 1000), 1)
  )
  delete from ${names.t.moderation} m using doomed where m.${md.id} = doomed.${md.id};
  get diagnostics v_count = row_count;
  return v_count;
end;
$$;
${serviceGrant(`${fn}(integer)`)}`;
}

/**
 * The upgrade from ai-chat 6: runs, approvals and steps outlive their chat,
 * runs and approvals get a tenant, runs get the typed usage columns, and
 * sources keep only http and https URLs. It runs before the module's file, so
 * it adds the columns it backfills. Over the app's own tables it does nothing:
 * the app changes them in its schema files.
 */
export function aiChatEvidenceUpgrade(ctx: BlockSqlContext): string {
  const col = (table: string, column: string): string => ctx.col(table, column);

  const runs = ctx.table("runs");
  const approvals = ctx.table("approvals");
  const chats = ctx.table("chats");
  const statements: string[] = [];

  const keepChat = (table: string): void => {
    if (!ctx.owns(table)) {
      return;
    }

    const target = ctx.table(table);
    const chat = col(table, "chat");
    const key = sqlIdent(`${ctx.tableName(table).name}_chat_id_fkey`);

    statements.push(`do $$
declare
  v_name name;
begin
  for v_name in
    select con.conname from pg_constraint con
    where con.conrelid = '${target}'::regclass and con.contype = 'f'
      and con.confrelid = '${chats}'::regclass and con.confdeltype = 'c'
  loop
    execute format('alter table ${target.replaceAll("%", "%%")} drop constraint %I', v_name);
  end loop;
  if not exists (
    select 1 from pg_constraint con
    where con.conrelid = '${target}'::regclass and con.contype = 'f'
      and con.confrelid = '${chats}'::regclass
  ) then
    alter table ${target} add constraint ${key} foreign key (${chat}) references ${chats} (${col("chats", "id")}) on delete set null;
  end if;
end;
$$;
alter table ${target} alter column ${chat} drop not null;`);
  };

  keepChat("runs");
  keepChat("approvals");
  keepChat("steps");

  if (ctx.owns("runs")) {
    const usage = `x.${col("runs", "usage")}`;
    const id = ctx.idType;

    statements.push(
      `alter table ${runs} add column if not exists ${col("runs", "tenant")} ${id};`,
      ...RUN_TEXT_KEYS.map(
        ([column]) =>
          `alter table ${runs} add column if not exists ${col("runs", column)} text;`,
      ),
      ...RUN_TOKEN_KEYS.map(
        ([column]) =>
          `alter table ${runs} add column if not exists ${col("runs", column)} bigint check (${col("runs", column)} >= 0);`,
      ),
      `update ${runs} x set ${col("runs", "tenant")} = c.${col("chats", "tenant")}
from ${chats} c
where c.${col("chats", "id")} = x.${col("runs", "chat")} and x.${col("runs", "tenant")} is null;`,
      `update ${runs} x set
  ${col("runs", "inputTokens")} = ${usageCount(usage, "inputTokens")},
  ${col("runs", "outputTokens")} = ${usageCount(usage, "outputTokens")},
  ${col("runs", "cacheReadTokens")} = coalesce(${usageCount(usage, "cacheReadTokens")}, ${usageCount(usage, "cachedInputTokens")}),
  ${col("runs", "cacheWriteTokens")} = ${usageCount(usage, "cacheWriteTokens")},
  ${col("runs", "reasoningTokens")} = ${usageCount(usage, "reasoningTokens")},
  ${col("runs", "provider")} = ${usageText(usage, "provider")}
where x.${col("runs", "inputTokens")} is null;`,
    );
  }

  if (ctx.owns("approvals")) {
    statements.push(
      `alter table ${approvals} add column if not exists ${col("approvals", "tenant")} ${ctx.idType};`,
      `update ${approvals} x set ${col("approvals", "tenant")} = c.${col("chats", "tenant")}
from ${chats} c
where c.${col("chats", "id")} = x.${col("approvals", "chat")} and x.${col("approvals", "tenant")} is null;`,
    );
  }

  if (ctx.owns("sources")) {
    statements.push(
      `delete from ${ctx.table("sources")} x where x.${col("sources", "url")} is not null and x.${col("sources", "url")} !~* '^https?://';`,
    );
  }

  return statements.join("\n");
}
