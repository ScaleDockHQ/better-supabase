import { describe, expect, it } from "vitest";

import type { AnyBlocksConfig } from "../../../src/config/blocks.ts";

import {
  moduleBody,
  moduleTopics,
  renderBlocks,
} from "../../../src/sql/render.ts";
import { unnamedChecks } from "../unnamed-checks.ts";

const body = (modules: AnyBlocksConfig = {}) =>
  moduleBody("ai-chat", { modules })!;

const withModules = (names: readonly string[]): string =>
  renderBlocks([...names, "ai-chat"], { modules: {} })
    .filter((file) => file.contents.includes("ai_messages"))
    .map((file) => file.contents)
    .join("\n");

describe("ai-chat module", () => {
  it("owns the chat, message tree and run tables", () => {
    const sql = body();

    for (const table of [
      "ai_projects",
      "ai_chats",
      "ai_messages",
      "ai_runs",
      "ai_tool_approvals",
      "ai_tool_policies",
      "ai_pending_inputs",
      "ai_message_sources",
      "ai_message_feedback",
      "ai_chat_shares",
      "ai_model_catalog",
      "ai_moderation_events",
    ]) {
      expect(sql).toContain(`create table "better_supabase"."${table}" (`);
    }

    expect(sql).toContain('primary key ("chat_id", "id")');
    expect(sql).toContain(
      'foreign key ("chat_id", "parent_id") references "better_supabase"."ai_messages" ("chat_id", "id")',
    );
  });

  it("checks part types against the canonical message format", () => {
    const sql = body();

    expect(sql).toContain('@.type == "tool-approval"');
    expect(sql).toContain("jsonb_path_exists");
  });

  it("stores only the hash of a share token", () => {
    const sql = body();

    expect(sql).toContain('"token_hash" text not null unique');
    expect(sql).toContain("encode(sha256(convert_to(v_token, 'UTF8')), 'hex')");
    expect(sql).toContain(
      'grant execute on function "better_supabase"."get_shared_ai_chat"(text) to anon, authenticated, service_role;',
    );
  });

  it("keeps replies, claims and the catalog for the service role", () => {
    const sql = body();

    for (const signature of [
      '"upsert_ai_assistant_message"(uuid, jsonb, text, text, text, text, json, uuid)',
      '"claim_ai_chat_stream"(uuid, text, text, text, text, text)',
      '"release_ai_chat_stream"(uuid, text, text, jsonb, text, text, bigint)',
      '"upsert_ai_models"(jsonb, boolean)',
      '"purge_ai_chats"(integer)',
      '"attach_ai_run"(uuid, text)',
      '"record_ai_run_step"(uuid, jsonb)',
      '"get_ai_harness_session"(uuid, text)',
      '"upsert_ai_harness_session"(uuid, text, jsonb, text)',
      '"lock_ai_harness_session"(uuid, text, text, integer)',
      '"unlock_ai_harness_session"(uuid, text, text)',
    ]) {
      expect(sql).toContain(
        `revoke execute on function "better_supabase".${signature} from public, anon, authenticated;`,
      );
    }
  });

  it("keeps durable runs, run steps and harness sessions", () => {
    const sql = body();

    expect(sql).toContain('"external_run_id" text');
    expect(sql).toContain('unique ("run_id", "step_key")');
    expect(sql).toContain('primary key ("chat_id", "harness_id")');
    expect(sql).not.toContain("create policy ai_harness_sessions_owner_read");
    expect(sql).not.toMatch(
      /grant select on "?[\w.]*"?\.?"?ai_harness_sessions"? to authenticated/,
    );
    expect(sql).toContain("for update skip locked");

    for (const signature of [
      '"get_ai_run"(uuid)',
      '"list_ai_runs"(uuid, boolean, integer)',
      '"list_pending_ai_tool_approvals"(integer)',
      '"list_ai_run_steps"(uuid)',
    ]) {
      expect(sql).toContain(
        `grant execute on function "better_supabase".${signature} to authenticated, service_role;`,
      );
    }
  });

  it("keeps every sandbox, a harness session's included, in ai_sandboxes", () => {
    const sql = body();

    expect(sql).toContain('create table "better_supabase"."ai_sandboxes" (');
    expect(unnamedChecks(sql)).toMatch(/"harness_id" text check/);
    expect(sql).not.toMatch(/ai_harness_sessions" \([^;]*"sandbox_id"/);
    expect(sql).toContain("default 600");

    for (const signature of [
      '"register_ai_sandbox"(uuid, text, text, jsonb)',
      '"idle_ai_sandboxes"(integer, integer)',
      '"finish_ai_sandbox_stop"(uuid, boolean, text)',
    ]) {
      expect(sql).toContain(
        `revoke execute on function "better_supabase".${signature} from public, anon, authenticated;`,
      );
    }

    expect(() =>
      body({ "ai-chat": { options: { sandboxIdleAfter: 0 } } }),
    ).toThrow(/sandboxIdleAfter/);
  });

  it("checks the default permission keys and takes overrides", () => {
    expect(body()).toContain("'ai_chat.create'");

    const sql = body({ "ai-chat": { permissions: { create: "chat.write" } } });

    expect(sql).toContain("'chat.write'");
    expect(sql).not.toContain("'ai_chat.create'");
  });

  it("limits models by plan only with the entitlements module", () => {
    expect(body()).toContain('(cardinality(x."plans") = 0 or false)');
    expect(withModules(["organizations", "entitlements"])).toContain(
      "better_supabase.tenant_entitlements(v_tenant)",
    );
  });

  it("emits outbox events when the outbox is installed", () => {
    const sql = withModules(["outbox"]);

    expect(sql).toContain("emit_event('ai_chat_message.completed'");
    expect(sql).toContain("emit_event('ai_chat.shared'");
    expect(body()).not.toContain("emit_event(");
  });

  it("joins private topics per chat and per user", () => {
    const sql = body();

    expect(sql).toContain("like 'ai-chat:%'");
    expect(sql).toContain("= 'ai-chats:' || (select auth.uid())::text");
    expect(moduleTopics(["ai-chat"])).toEqual(
      expect.arrayContaining([
        { module: "ai-chat", topic: "ai-chat:{chatId}" },
        { module: "ai-chat", topic: "ai-chats:{userId}" },
      ]),
    );
  });

  it("takes topics, intervals and the id type from the config", () => {
    const sql = body({
      "ai-chat": {
        idType: "bigint",
        options: {
          topic: "chat",
          listTopic: "chats",
          temporaryTtl: "2 hours",
          staleAfter: "1 minute",
        },
      },
    });

    expect(sql).toContain("'chat:' || chat::text");
    expect(sql).toContain("interval '2 hours'");
    expect(sql).toContain("interval '1 minute'");
    expect(sql).toContain('"tenant_id" bigint not null');
    expect(() =>
      body({ "ai-chat": { options: { topic: "Bad Topic" } } }),
    ).toThrow(/options.topic/);
    expect(() =>
      body({ "ai-chat": { options: { topic: "same", listTopic: "same" } } }),
    ).toThrow(/must differ/);
    expect(() =>
      body({ "ai-chat": { options: { staleAfter: "soon" } } }),
    ).toThrow(/options.staleAfter/);
  });

  it("writes nothing in custom mode", () => {
    expect(
      moduleBody("ai-chat", { modules: { "ai-chat": { mode: "custom" } } }),
    ).toBeUndefined();
  });
});

/** The body of one rendered function, from its `create` to its closing `$$;`. */
const functionBody = (sql: string, name: string): string => {
  const start = sql.indexOf(
    `create or replace function "better_supabase"."${name}"(`,
  );

  expect([name, start]).not.toEqual([name, -1]);

  return sql.slice(start, sql.indexOf("\n$$;", start));
};

describe("ai-chat stream claim", () => {
  it("returns the run a takeover displaces and cancels its stream", () => {
    const claim = functionBody(body(), "ai_chat_claim_stream");

    expect(claim).toContain('"stream_cancel"(v_chat."active_stream_id")');
    expect(claim).toContain(
      "jsonb_build_object('run_id', v_run.\"id\", 'stream_id', v_chat.\"active_stream_id\", 'engine', v_run.\"engine\", 'external_run_id', v_run.\"external_run_id\")",
    );
    expect(claim).toContain("jsonb_build_object('displaced', v_displaced)");
    // Only a run that had not ended is displaced: its writer may still be alive.
    expect(claim.indexOf("if found then")).toBeGreaterThan(
      claim.indexOf('"ended_at" is null'),
    );
  });

  it("keeps the claim for the service role and the shared body uncallable", () => {
    const sql = body();
    const claim = functionBody(sql, "claim_ai_chat_stream");

    expect(claim).toContain("Only the server saves replies");
    expect(claim).toContain('"ai_chat_claim_stream"(');
    expect(functionBody(sql, "ai_chat_claim_stream")).not.toContain(
      "Only the server saves replies",
    );
    expect(sql).toContain(
      'revoke execute on function "better_supabase"."ai_chat_claim_stream"(uuid, text, text, text, text, text) from public, anon, authenticated;',
    );
  });
});

describe("ai-chat approval continuation", () => {
  it("decides a chat's approvals together and claims the next segment in the same call", () => {
    const sql = body();
    const decide = functionBody(sql, "decide_ai_tool_approvals");

    expect(sql).toContain(
      'grant execute on function "better_supabase"."decide_ai_tool_approvals"(uuid, jsonb) to authenticated, service_role;',
    );
    expect(sql).toContain(
      'grant execute on function "better_supabase"."record_ai_tool_approvals"(uuid, jsonb) to service_role;',
    );

    const batchRecord = functionBody(sql, "record_ai_tool_approvals");

    expect(batchRecord).toContain('"record_ai_tool_approval"(');
    expect(batchRecord).toContain("AI_APPROVAL_INVALID");
    // The chat row is locked before the first decision, so two calls run one
    // after the other and the second sees what the first decided.
    expect(decide.indexOf("for update")).toBeGreaterThan(-1);
    expect(decide.indexOf("for update")).toBeLessThan(
      decide.indexOf('"decide_ai_tool_approval"('),
    );
    expect(decide.indexOf('"decide_ai_tool_approval"(')).toBeLessThan(
      decide.indexOf('"ai_chat_continue_turn"('),
    );
    expect(decide).toContain("ACTOR_APPROVAL_FORBIDDEN");
    expect(decide).toContain("AI_APPROVAL_NOT_FOUND");
  });

  it("claims a continuation only when nothing is pending and the turn was not continued", () => {
    const sql = body();
    const turn = functionBody(sql, "ai_chat_continue_turn");

    expect(turn).toContain("'reason', 'pending'");
    expect(turn).toContain("'reason', 'not_durable'");
    expect(turn).toContain("'reason', 'continued'");
    expect(turn).toContain("'reason', 'busy'");
    expect(turn.indexOf("for update")).toBeLessThan(
      turn.indexOf('"decision" is null'),
    );
    expect(turn).toContain('"ai_chat_claim_stream"(');
    expect(sql).toContain(
      'revoke execute on function "better_supabase"."ai_chat_continue_turn"(uuid) from public, anon, authenticated;',
    );
  });

  it("names the chat of the segment it claims", () => {
    const turn = functionBody(body(), "ai_chat_continue_turn");

    expect(turn).toContain(`'continued', true, 'chat_id', v_run."chat_id"`);
    expect(turn).toContain(
      `'continued', true, 'resumed', true, 'chat_id', v_run."chat_id"`,
    );
  });

  it("takes the chat from the run that asked, whose pass is over", () => {
    const turn = functionBody(body(), "ai_chat_continue_turn");

    const handover = turn.indexOf(
      'if v_chat."active_run_id" = v_run."id" then',
    );

    // The approvals of a run are recorded after its pass, so a decision that
    // arrives before that run is released does not find the chat busy.
    expect(handover).toBeGreaterThan(-1);
    expect(turn.indexOf('"decision" is null')).toBeLessThan(handover);
    expect(handover).toBeLessThan(turn.indexOf('"ai_chat_claim_stream"('));
    expect(turn.slice(handover)).toContain(
      'set "active_stream_id" = null, "active_run_id" = null',
    );
    expect(turn.slice(handover)).toContain("'stream.ended'");
  });

  it("lets the server continue a turn from a decided approval", () => {
    const sql = body();

    expect(functionBody(sql, "continue_ai_chat_turn")).toContain(
      "Only the server records this",
    );
    expect(sql).toContain(
      'revoke execute on function "better_supabase"."continue_ai_chat_turn"(text) from public, anon, authenticated;',
    );
  });
});

describe("ai-chat tool approvals with the provider's approver templates", () => {
  const withProvider = (
    isApprover?: string,
    model: "provider" | "roles" = "provider",
  ) =>
    moduleBody("ai-chat", {
      modules: { permissions: { model } },
      accessProvider: {
        name: "stub",
        scope: "organization",
        idType: "uuid",
        functions: {
          idsWith: "authz.ids_with({permission}, {scope})",
          isPlatform: "authz.is_platform({permission})",
          ...(isApprover === undefined ? {} : { isApprover }),
        },
      },
    })!;

  it("asks isApprover with kind ai-tool and the tool name, never the requester", () => {
    const sql = withProvider(
      "authz.is_approver({kind}, {subject}, {tenant}, '{scope}')",
    );

    expect(sql).toContain(
      `v_row."owner_id" is distinct from (select auth.uid()) and coalesce((authz.is_approver('ai-tool', v_row."tool", (select c."tenant_id" from "better_supabase"."ai_chats" c where c."id" = v_row."chat_id"), 'organization')), false)`,
    );
    expect(sql).not.toContain("can_approve");
    expect(sql).toContain(
      "a user the authorization provider's isApprover allows other than the chat's owner",
    );
  });

  it("ignores the provider outside the provider access model", () => {
    const sql = withProvider(
      "authz.is_approver({kind}, {subject}, {tenant})",
      "roles",
    );

    expect(sql).not.toContain("is_approver");
    expect(sql).not.toContain("can_approve");
  });

  it("lets the owner decide without isApprover", () => {
    const sql = body();
    const decide = sql.slice(sql.indexOf("decide_ai_tool_approval"));

    expect(decide).toContain("= (select auth.uid())");
    expect(decide).not.toContain("can_approve");
  });

  it("records token usage on the usage block's meters", () => {
    expect(body()).not.toContain("record_usage");

    const sql = withModules(["usage"]);

    expect(sql).toContain('"better_supabase"."record_usage"(');
    expect(sql).toContain("'ai.input_tokens'");
    expect(sql).toContain("'ai.output_tokens'");

    const off = renderBlocks(["usage", "ai-chat"], {
      modules: { "ai-chat": { options: { meterUsage: false } } },
    })
      .filter((file) => file.module === "ai-chat")
      .map((file) => file.contents)
      .join("\n");

    expect(off).not.toContain("record_usage");
  });
});
