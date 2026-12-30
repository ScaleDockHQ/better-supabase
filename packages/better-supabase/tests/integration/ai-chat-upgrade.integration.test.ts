import { Client } from "pg";
import { afterAll, beforeAll, describe, expect, it } from "vitest";

import type { ScratchDatabase } from "./scratch-database.ts";

import { renderBlocks } from "../../src/sql/render.ts";
import { upgradePlan } from "../../src/sql/upgrade.ts";
import { reachable } from "./block-session.ts";
import { createScratchDatabase } from "./scratch-database.ts";

const live = await reachable();

const S = "better_supabase";
const OWNER = "00000000-0000-4000-8000-0000000000f1";
const TENANT = "00000000-0000-4000-8000-0000000000f2";
const CHAT = "00000000-0000-4000-8000-0000000000f3";
const EMPTY = "00000000-0000-4000-8000-0000000000f4";

// What jsonb made of `{"b": 1, "a": {"z": 1, "y": 2}, "aa": 3, "b": 4}`: it
// sorts the keys by length, then by bytes, and keeps the last `b`.
const STORED = '{"a": {"y": 2, "z": 1}, "b": 4, "aa": 3}';

// An answer the way a model sends it: keys out of order, one of them twice,
// uneven spacing.
const ANSWER = '{"zeta":1,  "alpha":{"b":[2,1],"a":null},"zeta":2, "m" : "x"}';

/**
 * Puts the tables and the function that version 11 changed back the way version
 * 10 left them. The `api` wrapper of the old signature is not here: the schema
 * diff drops it, not the upgrade step.
 */
const VERSION_10 = `
alter table ${S}.ai_chats drop column summary, drop column summary_through_id;
alter table ${S}.ai_messages alter column native type jsonb using native::jsonb;
drop function ${S}.set_ai_chat_summary(uuid, text, text);
drop function ${S}.upsert_ai_assistant_message(uuid, jsonb, text, text, text, text, json, uuid);
create function ${S}.upsert_ai_assistant_message(
  chat uuid, message jsonb, parent_id text default null, status text default 'complete',
  model text default null, format text default null, native jsonb default null, run uuid default null
) returns jsonb language sql as $$ select '{}'::jsonb $$;
`;

const ROWS = `
insert into auth.users (id, email) values ('${OWNER}', 'upgrade@example.test');
insert into ${S}.ai_chats (id, tenant_id, owner_id, title, current_leaf_id)
values ('${CHAT}', '${TENANT}', '${OWNER}', 'Before the upgrade', 'a1'),
  ('${EMPTY}', '${TENANT}', '${OWNER}', 'No messages', null);
insert into ${S}.ai_messages (chat_id, id, parent_id, owner_id, role, parts, format, native)
values ('${CHAT}', 'u1', null, '${OWNER}', 'user', '[{"type":"text","text":"Hi"}]', 'ai-sdk-ui', null),
  ('${CHAT}', 'a1', 'u1', '${OWNER}', 'assistant', '[{"type":"text","text":"Hello"}]', 'openai',
    '{"b": 1, "a": {"z": 1, "y": 2}, "aa": 3, "b": 4}');
`;

interface Column {
  readonly name: string;
  readonly type: string;
}

/**
 * The ai-chat 10 to 11 step on tables that hold rows. It runs on a database of
 * its own, so the type change of `ai_messages.native` never locks a table
 * another suite reads. `tests/sql/modules/ai-chat-upgrades.test.ts` covers the
 * SQL the step renders; this file runs it. The length check of `summary` is not
 * the step's: it comes from the module file through the schema diff, and
 * `ai_chat_summary_native.test.sql` tests it on the migrated stack.
 */
describe.skipIf(!live)("ai-chat 10 to 11 on a database with rows", () => {
  let database: ScratchDatabase | undefined;
  let client: Client;
  let step: string;
  let body: string;
  let before: { chats: unknown[]; messages: unknown[] };

  const rows = async <T>(sql: string, values?: unknown[]): Promise<T[]> =>
    (await client.query(sql, values)).rows;

  const columns = (
    table: string,
    names: readonly string[],
  ): Promise<Column[]> =>
    rows<Column>(
      `select a.attname as name, format_type(a.atttypid, a.atttypmod) as type
       from pg_attribute a
       where a.attrelid = $1::regclass and a.attname = any($2) and not a.attisdropped
       order by a.attname`,
      [`${S}.${table}`, names],
    );

  const signatures = (): Promise<{ args: string }[]> =>
    rows(
      `select pg_get_function_identity_arguments(p.oid) as args
       from pg_proc p
       where p.pronamespace = $1::regnamespace and p.proname = 'upsert_ai_assistant_message'`,
      [S],
    );

  const snapshot = async (): Promise<typeof before> => ({
    chats: await rows(
      `select id, tenant_id, owner_id, title, current_leaf_id, created_at, updated_at
       from ${S}.ai_chats order by id`,
    ),
    messages: await rows(
      `select chat_id, id, parent_id, owner_id, role, parts, format, seq, created_at, native::text as native
       from ${S}.ai_messages order by seq`,
    ),
  });

  /** Runs a statement as the service role and returns its one value. */
  const asService = async <T>(sql: string, values: unknown[]): Promise<T> => {
    await client.query("begin");

    try {
      await client.query(
        `select set_config('request.jwt.claims', '{"role":"service_role"}', true)`,
      );
      await client.query("set local role service_role");

      const {
        rows: [row],
      } = await client.query<{ value: T }>(sql, values);

      await client.query("commit");

      if (row === undefined) {
        throw new Error("ai-chat upgrade: the statement returned no row");
      }

      return row.value;
    } catch (error) {
      await client.query("rollback");
      throw error;
    }
  };

  beforeAll(async () => {
    database = await createScratchDatabase("aichat");
    client = new Client({ connectionString: database.url });
    await client.connect();

    const files = renderBlocks(["ai-chat"], { rerunnable: true }).filter(
      (file) => file.kind === "schema",
    );

    const module = files.find((file) => file.module === "ai-chat");
    const [plan] = upgradePlan([{ module: "ai-chat", version: 10 }]);

    if (module === undefined || plan === undefined) {
      throw new Error("ai-chat upgrade: no module file or no plan");
    }

    body = module.contents;
    step = plan.steps.map((entry) => entry.sql).join("\n");

    await database.run(files.map((file) => file.contents));
    await database.run([VERSION_10, ROWS]);
    before = await snapshot();
  }, 120_000);

  // A setup that failed half way has made the database too, so the drop
  // never depends on the connection.
  afterAll(async () => {
    try {
      await client.end();
    } finally {
      await database?.drop();
    }
  });

  it("starts from the version 10 tables", async () => {
    expect(await columns("ai_messages", ["native"])).toEqual([
      { name: "native", type: "jsonb" },
    ]);
    expect(
      await columns("ai_chats", ["summary", "summary_through_id"]),
    ).toEqual([]);
    expect(before.messages).toHaveLength(2);
    expect(before.messages[1]).toMatchObject({ id: "a1", native: STORED });
  });

  it("plans steps from 10 to 12", () => {
    expect(
      upgradePlan([{ module: "ai-chat", version: 10 }]).map((plan) => ({
        from: plan.from,
        to: plan.to,
        steps: plan.steps.map((entry) => entry.from),
      })),
    ).toEqual([{ from: 10, to: 12, steps: [10, 11] }]);
  });

  it("changes the columns and keeps every row", async () => {
    await client.query(step);
    await client.query(body);

    expect(await columns("ai_messages", ["native"])).toEqual([
      { name: "native", type: "json" },
    ]);
    // The summary ends at a message, so its column has the type of the leaf.
    expect(
      await columns("ai_chats", [
        "current_leaf_id",
        "summary",
        "summary_through_id",
      ]),
    ).toEqual([
      { name: "current_leaf_id", type: "text" },
      { name: "summary", type: "text" },
      { name: "summary_through_id", type: "text" },
    ]);

    // Every column the rows had, and the answer as jsonb printed it.
    expect(await snapshot()).toEqual(before);
    expect(
      await rows(
        `select id, summary, summary_through_id from ${S}.ai_chats order by id`,
      ),
    ).toEqual([
      { id: CHAT, summary: null, summary_through_id: null },
      { id: EMPTY, summary: null, summary_through_id: null },
    ]);
  });

  it("leaves one function that saves an answer, with native as json", async () => {
    expect(await signatures()).toEqual([
      {
        args: "chat uuid, message jsonb, parent_id text, status text, model text, format text, native json, run uuid",
      },
    ]);
  });

  it("reads an old answer and saves a new one byte for byte", async () => {
    const saved = await asService<Record<string, unknown>>(
      `select ${S}.upsert_ai_assistant_message(
         $1, '{"id":"a2","role":"assistant","parts":[{"type":"text","text":"Again"}]}',
         'a1', 'complete', 'gpt-test', 'openai', $2::json
       ) as value`,
      [CHAT, ANSWER],
    );

    expect(saved).toMatchObject({
      created: true,
      message_id: "a2",
      parent_id: "a1",
    });

    const path = await asService<
      { id: string; native: string | null; format: string | null }[]
    >(`select ${S}.ai_message_path($1, null, true) as value`, [CHAT]);

    expect(
      path.map((message) => [message.id, message.format, message.native]),
    ).toEqual([
      ["u1", "ai-sdk-ui", null],
      ["a1", "openai", STORED],
      ["a2", "openai", ANSWER],
    ]);
  });

  it("keeps a summary on a chat that existed before", async () => {
    expect(
      await asService<boolean>(
        `select ${S}.set_ai_chat_summary($1, 'They said hello.', 'a1') as value`,
        [CHAT],
      ),
    ).toBe(true);
    expect(
      await rows(
        `select summary, summary_through_id from ${S}.ai_chats where id = $1`,
        [CHAT],
      ),
    ).toEqual([{ summary: "They said hello.", summary_through_id: "a1" }]);

    await expect(
      asService(
        `select ${S}.set_ai_chat_summary($1, 'No such message.', 'a9') as value`,
        [EMPTY],
      ),
    ).rejects.toMatchObject({ code: "P0002" });
  });

  it("runs again without touching what version 11 wrote", async () => {
    const written = await snapshot();

    await client.query(step);
    await client.query(body);

    expect(await snapshot()).toEqual(written);
    expect(written.messages[2]).toMatchObject({ id: "a2", native: ANSWER });
    expect(
      await rows(
        `select summary, summary_through_id from ${S}.ai_chats where id = $1`,
        [CHAT],
      ),
    ).toEqual([{ summary: "They said hello.", summary_through_id: "a1" }]);
    expect(await signatures()).toHaveLength(1);
  });
});
