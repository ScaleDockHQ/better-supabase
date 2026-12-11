import type { BlockSqlContext } from "../context.ts";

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
