import type { BlockSqlContext } from "../context.ts";
import type { BlockSqlUpgrade } from "../module-types.ts";

import { sqlString } from "../../core/template.ts";
import { aiChatEvidenceUpgrade } from "./ai-chat-evidence.ts";

/**
 * The upgrade from ai-chat 7. It runs before the module's file, so it adds the
 * new columns of the tables the module owns; the file creates the new tables.
 * Over the app's own tables it does nothing: the app changes them in its schema
 * files.
 */
export function aiChatUpgradeFrom7(ctx: BlockSqlContext): string {
  const statements: string[] = [];

  const add = (table: string, column: string, definition: string): void => {
    if (ctx.owns(table) && ctx.has(table, column)) {
      statements.push(
        `alter table ${ctx.table(table)} add column if not exists ${ctx.col(table, column)} ${definition};`,
      );
    }
  };

  add("approvals", "request", "uuid");
  add("approvals", "consumedAt", "timestamptz");
  // The new columns' checks, keys and the participant kinds' checks come
  // from the module file, through the schema diff, under the file's names.
  add("runs", "parent", "uuid");
  add("runs", "actorKind", "text");
  add("runs", "actor", "text");
  add("runs", "agent", "text");
  add("chats", "subjectType", "text");
  add("chats", "subjectId", "text");
  add("participants", "contact", "uuid");

  // set_ai_run_cost takes the run as a fourth argument.
  statements.push(
    `drop function if exists ${ctx.fn("set_ai_run_cost")}(text, bigint, jsonb);`,
  );

  return statements.join("\n");
}

/**
 * The upgrade from ai-chat 10: the summary columns of the chats table, `native`
 * as `json`, and the old `upsert_ai_assistant_message` signature dropped. Over
 * the app's own tables it leaves the columns to the app's schema files.
 */
export function aiChatUpgradeFrom10(ctx: BlockSqlContext): string {
  const statements: string[] = [];

  if (ctx.owns("chats")) {
    if (ctx.has("chats", "summary")) {
      statements.push(
        `alter table ${ctx.table("chats")} add column if not exists ${ctx.col("chats", "summary")} text;`,
      );
    }

    if (ctx.has("chats", "summaryThrough")) {
      const chats = ctx.table("chats");

      // The column takes the type of the leaf column, which holds a message
      // id too (text or uuid, by the messages option).
      statements.push(`do $$
begin
  execute format(
    'alter table ${chats.replaceAll("%", "%%")} add column if not exists %I %s',
    ${sqlString(ctx.colName("chats", "summaryThrough"))},
    (select format_type(a.atttypid, a.atttypmod) from pg_attribute a
      where a.attrelid = '${chats}'::regclass and a.attname = ${sqlString(ctx.colName("chats", "leaf"))})
  );
end;
$$;`);
    }
  }

  if (ctx.owns("messages") && ctx.has("messages", "native")) {
    const native = ctx.col("messages", "native");

    statements.push(
      `alter table ${ctx.table("messages")} alter column ${native} type json using ${native}::json;`,
    );
  }

  statements.push(
    `drop function if exists ${ctx.fn("upsert_ai_assistant_message")}(uuid, jsonb, text, text, text, text, jsonb, uuid);`,
  );

  return statements.join("\n");
}

/** The version changes of the `ai-chat` module, newest first. */
export const AI_CHAT_UPGRADES: readonly BlockSqlUpgrade[] = [
  {
    from: 11,
    description:
      "record_ai_tool_approvals(chat, approvals) records several waiting tool calls of a chat in one transaction for the service role and returns them as a jsonb array. No table changes.",
    sql: () => "",
  },
  {
    from: 10,
    description:
      "ai_messages.native is json instead of jsonb, so a stored answer keeps the key order of the model's output and the next turn sends the same bytes to the prompt cache; rows written before the upgrade keep the order jsonb gave them. upsert_ai_assistant_message takes native as json (the upgrade drops the jsonb signature), and ai_message_path returns native as JSON text. ai_chats gains summary and summary_through_id: set_ai_chat_summary(chat, summary, through_message_id) keeps the summary of the older messages on the chat for the service role. A second claim_ai_chat_stream of the stream that holds the chat records external_run_id on the run when it has none.",
    sql: (ctx) => aiChatUpgradeFrom10(ctx),
  },
  {
    from: 9,
    description:
      "claim_ai_chat_stream returns displaced ({ run_id, stream_id, engine, external_run_id }) when it takes over from a run that had not ended, and cancels that run's stream, so the server can end the writer it replaced. decide_ai_tool_approvals(chat, decisions) decides several waiting tool calls of a chat in one transaction and, when none of the turn's approvals is pending after it, claims the next segment of the durable turn in the same call. continue_ai_chat_turn(approval_id) makes that claim for the service role, for a decision made elsewhere. Both return { continued, chat_id, stream_id, run_id, external_run_id, message_id } or { continued: false, reason }. No table changes.",
    sql: () => "",
  },
  {
    from: 8,
    description:
      "ai_notice_receipts is new: record_ai_notice keeps the first time a person was shown a version of the AI notice in a chat, and list_ai_notices reads the receipts. Existing chats have none.",
    sql: () => "",
  },
  {
    from: 7,
    description:
      'options.approvals: "block" files each waiting tool call as an approval request (subject type options.approvalSubject, default ai_tool_approval, subject id the approval id, action the tool name) under the tenant\'s approval rules, and set_ai_tool_policy keeps an ask rule per tool there. ai_tool_approvals gains request_id, the request it was filed as, and consumed_at: consume_ai_tool_approval uses an approved call once, against the fingerprint of the tool input, in either mode. ai_run_events and ai_run_handoffs record what a run did and its agent handoffs, and ai_runs gains parent_run_id, actor_kind, actor_id and agent_id (update_ai_run). ai_chats gains subject_type and subject_id for the record a chat is about (list_ai_chats_for_subject), and ai_chat_participants gains contact_id with the kind contact. set_ai_run_cost takes the run as a fourth argument (the upgrade drops the three-argument function) and, like release_ai_chat_stream, meters the cost on options.costMeter (ai.cost_micro_usd) once per run when the usage block is installed.',
    sql: (ctx) => aiChatUpgradeFrom7(ctx),
  },
  {
    from: 6,
    description:
      "ai_runs, ai_tool_approvals and ai_run_steps outlive their chat: chat_id takes nulls and its foreign key is on delete set null, so deleting a chat keeps the cost and approval evidence. ai_runs and ai_tool_approvals gain tenant_id (filled from the chat; the upgrade backfills it) and the data-lifecycle tenant purge deletes them. ai_runs gains provider, response_model, finish_reason and the bigint token columns input_tokens, output_tokens, cache_read_tokens, cache_write_tokens and reasoning_tokens (named after the OpenTelemetry gen_ai.usage attributes), which release_ai_chat_stream and set_ai_run_cost fill from the usage object; the upgrade backfills them from usage, reading the old cachedInputTokens key as cache_read_tokens. ai_usage_by_user returns cache_read_tokens instead of cached_input_tokens. ai_message_sources keeps only http and https URLs: the upgrade deletes the other rows and a check refuses them. purge_ai_moderation_events deletes moderation events older than options.moderationRetention (180 days by default).",
    sql: (ctx) => aiChatEvidenceUpgrade(ctx),
  },
];
