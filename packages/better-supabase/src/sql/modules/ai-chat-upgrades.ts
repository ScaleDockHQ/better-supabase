import type { BlockSqlContext } from "../context.ts";

import { sqlString } from "../../core/template.ts";
import { AI_RUN_ACTOR_KINDS, participantKinds } from "./ai-chat-tables.ts";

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
  add(
    "runs",
    "parent",
    `uuid references ${ctx.table("runs")} (${ctx.col("runs", "id")}) on delete set null`,
  );
  add(
    "runs",
    "actorKind",
    `text check (${ctx.col("runs", "actorKind")} in (${AI_RUN_ACTOR_KINDS.map(sqlString).join(", ")}))`,
  );
  add(
    "runs",
    "actor",
    `text check (length(${ctx.col("runs", "actor")}) <= 200)`,
  );
  add(
    "runs",
    "agent",
    `text check (length(${ctx.col("runs", "agent")}) <= 200)`,
  );

  add(
    "chats",
    "subjectType",
    `text check (length(${ctx.col("chats", "subjectType")}) <= 100)`,
  );
  add(
    "chats",
    "subjectId",
    `text check (length(${ctx.col("chats", "subjectId")}) <= 200)`,
  );
  add("participants", "contact", "uuid");

  if (
    ctx.owns("participants") &&
    ctx.has("participants", "contact") &&
    ctx.has("participants", "kind")
  ) {
    const table = ctx.table("participants");
    const kind = ctx.col("participants", "kind");
    const contact = ctx.col("participants", "contact");

    // The kind checks gain contact; the plan drops the old ones first.
    statements.push(`alter table ${table} add constraint bsb_ai_chat_participants_kind_check check (${kind} in (${participantKinds(ctx)}));
alter table ${table} add constraint bsb_ai_chat_participants_check check (
    (${kind} = 'user' and ${ctx.col("participants", "user")} is not null)
    or (${kind} = 'team' and ${ctx.has("participants", "team") ? `${ctx.col("participants", "team")} is not null` : "false"})
    or (${kind} = 'customer' and ${ctx.has("participants", "customerUser") ? `${ctx.col("participants", "customerUser")} is not null` : "false"})
    or (${kind} = 'external' and ${ctx.has("participants", "email") ? `${ctx.col("participants", "email")} is not null` : "false"})
    or (${kind} = 'contact' and ${contact} is not null)
  );`);
  }

  if (
    ctx.owns("chats") &&
    ctx.has("chats", "subjectType") &&
    ctx.has("chats", "subjectId")
  ) {
    statements.push(
      `alter table ${ctx.table("chats")} add constraint bsb_ai_chats_subject_check check ((${ctx.col("chats", "subjectType")} is null) = (${ctx.col("chats", "subjectId")} is null));`,
    );
  }

  // set_ai_run_cost takes the run as a fourth argument.
  statements.push(
    `drop function if exists ${ctx.fn("set_ai_run_cost")}(text, bigint, jsonb);`,
  );

  return statements.join("\n");
}
