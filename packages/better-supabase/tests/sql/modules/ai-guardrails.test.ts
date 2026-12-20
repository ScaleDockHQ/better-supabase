import { describe, expect, it } from "vitest";

import type { AnyBlocksConfig } from "../../../src/config/blocks.ts";

import { moduleBody } from "../../../src/sql/render.ts";

const body = (modules: AnyBlocksConfig = {}) =>
  moduleBody("ai-guardrails", { modules })!;

describe("ai-guardrails module", () => {
  it("owns the policy and decision tables, service role only", () => {
    const sql = body();

    expect(sql).toContain(
      'create table "better_supabase"."guardrail_policies" (',
    );
    expect(sql).toContain(
      'create table "better_supabase"."guardrail_decisions" (',
    );
    expect(sql).not.toMatch(/to authenticated/);

    for (const name of [
      "set_guardrail_policy",
      "get_guardrail_policy",
      "record_guardrail_decision",
      "list_guardrail_decisions",
      "purge_guardrail_decisions",
    ]) {
      expect(sql).toMatch(
        new RegExp(
          `revoke execute on function "better_supabase"."${name}"\\([^)]*\\) from public, anon, authenticated`,
        ),
      );
    }
  });

  it("keeps a hash of the content, never the content", () => {
    const sql = body();

    expect(sql).toContain("content_hash");
    expect(sql).not.toMatch(/\bcontent text\b/);
  });

  it("takes every stage and outcome and logs the deciding policy", () => {
    const sql = body();

    expect(sql).toContain(
      `check ("stage" in ('input', 'output', 'tool_input', 'tool_output', 'retrieval'))`,
    );
    expect(sql).toContain(
      `check ("decision" in ('allow', 'flag', 'redact', 'block'))`,
    );
    expect(sql).toMatch(
      /"policy_id" uuid references "better_supabase"."guardrail_policies" \("id"\) on delete set null/,
    );
    expect(sql).toContain("when 'tool_output' then 'input'");
    expect(sql).toContain("when 'tool_input' then 'output'");
  });

  it("keeps decisions 180 days by default", () => {
    expect(body()).toContain("interval '180 days'");
  });

  it("validates the retention interval", () => {
    expect(
      body({ "ai-guardrails": { options: { retention: "30 days" } } }),
    ).toContain("interval '30 days'");
    expect(() =>
      body({ "ai-guardrails": { options: { retention: "forever" } } }),
    ).toThrow(/retention/);
  });
});
