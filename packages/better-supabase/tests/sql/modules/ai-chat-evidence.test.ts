import { describe, expect, it } from "vitest";

import { moduleBody } from "../../../src/sql/render.ts";
import { upgradePlan } from "../../../src/sql/upgrade.ts";

const body = (): string => moduleBody("ai-chat", { modules: {} })!;

describe("ai-chat evidence", () => {
  it("keeps runs, approvals and steps when their chat is deleted", () => {
    const sql = body();

    for (const table of ["ai_runs", "ai_tool_approvals", "ai_run_steps"]) {
      const start = sql.indexOf(`create table "better_supabase"."${table}" (`);
      const definition = sql.slice(start, sql.indexOf(");", start));

      expect(definition).toContain(
        `"chat_id" uuid references "better_supabase"."ai_chats" ("id") on delete set null`,
      );
    }

    expect(sql).toMatch(
      /create table "better_supabase"\."ai_runs" \(\n {2}"id" uuid primary key default gen_random_uuid\(\),\n {2}"tenant_id" uuid,/,
    );
    expect(sql).toContain('"fill_ai_tool_approval_tenant"()');
  });

  it("stores the response detail and the gen_ai token counts of a run", () => {
    const sql = body();

    for (const column of [
      '"provider" text',
      '"response_model" text',
      '"finish_reason" text',
      '"input_tokens" bigint',
      '"output_tokens" bigint',
      '"cache_read_tokens" bigint',
      '"cache_write_tokens" bigint',
      '"reasoning_tokens" bigint',
    ]) {
      expect(sql).toContain(column);
    }

    expect(sql).toMatch(
      /"cache_read_tokens" = coalesce\(case when jsonb_typeof\(coalesce\(release_ai_chat_stream\.usage/,
    );
    expect(sql).toMatch(
      /"finish_reason" = coalesce\(case when jsonb_typeof\(coalesce\(set_ai_run_cost\.usage/,
    );
    expect(sql).toContain("as cache_read_tokens");
    expect(sql).not.toContain("cached_input_tokens");
  });

  it("keeps only http and https source URLs", () => {
    const sql = body();

    expect(sql).toContain(`"url" text constraint`);
    expect(sql).toContain(`check ("url" ~* '^https?://')`);
    expect(sql).toContain("and (e ->> 'url' ~* '^https?://'");
  });

  it("purges moderation events after the retention", () => {
    const sql = body();

    expect(sql).toContain('"purge_ai_moderation_events"(batch integer');
    expect(sql).toContain("interval '180 days'");
    expect(
      moduleBody("ai-chat", {
        modules: {
          "ai-chat": { options: { moderationRetention: "365 days" } },
        },
      }),
    ).toContain("interval '365 days'");
  });

  it("moves the foreign keys and backfills on upgrade", () => {
    const [plan] = upgradePlan([{ module: "ai-chat", version: 6 }]);
    const sql = plan?.steps.map((step) => step.sql).join("\n") ?? "";

    expect(sql).toContain("con.confdeltype = 'c'");
    expect(sql).toContain(
      'alter table "better_supabase"."ai_runs" alter column "chat_id" drop not null;',
    );
    expect(sql).toContain(
      'add column if not exists "cache_read_tokens" bigint',
    );
    expect(sql).toContain("'cachedInputTokens'");
    expect(sql).toContain(
      `delete from "better_supabase"."ai_message_sources" x where x."url" is not null and x."url" !~* '^https?://';`,
    );
  });
});
