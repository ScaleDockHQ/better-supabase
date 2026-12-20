import { describe, expect, it } from "vitest";

import type { AnyBlocksConfig } from "../../../src/config/blocks.ts";

import { moduleBody } from "../../../src/sql/render.ts";
import { unnamedChecks } from "../unnamed-checks.ts";

const body = (modules: AnyBlocksConfig = {}) =>
  moduleBody("ai-keys", { modules })!;

describe("ai-keys module", () => {
  it("owns keys, batches and batch items, and leaves sandboxes to ai-chat", () => {
    const sql = body();

    for (const table of ["ai_provider_keys", "ai_batches", "ai_batch_items"]) {
      expect(sql).toContain(`create table "better_supabase"."${table}" (`);
    }

    expect(sql).not.toContain("ai_sandboxes");
  });

  it("stores keys as credential refs", () => {
    const sql = body();

    expect(unnamedChecks(sql)).toMatch(/credential_ref" jsonb not null check/);
    expect(sql).not.toMatch(/"(api_?key|token|secret)"/);
  });

  it("keeps resolving and polling to the service role", () => {
    const sql = body();

    for (const name of [
      "ai_provider_keys_for",
      "delete_ai_provider_keys",
      "due_ai_batches",
      "update_ai_batch",
      "upsert_ai_batch_items",
    ]) {
      expect(sql).toMatch(
        new RegExp(
          `revoke execute on function "better_supabase"."${name}"\\([^)]*\\) from public, anon, authenticated`,
        ),
      );
    }
  });

  it("rejects a key credential_ref outside the key's tenant", () => {
    expect(body()).toContain(
      "(upsert_ai_provider_key.credential_ref ->> 'tenant') is distinct from (upsert_ai_provider_key.tenant)::text",
    );
  });

  it("refuses secret-named settings and a non-https baseURL", () => {
    const sql = body();

    expect(sql).toContain("AI_PROVIDER_KEY_SETTINGS_SECRET");
    expect(sql).toContain(
      'like_regex "key|token|secret|passw|authorization" flag "i"',
    );
    expect(sql).toContain("AI_PROVIDER_KEY_BASE_URL_UNSAFE");
  });

  it("stamps last_used_at when it resolves keys, once a minute", () => {
    const sql = body();

    expect(sql).toContain('"last_used_at" timestamptz,');
    expect(sql).toMatch(
      /ai_provider_keys_for"\(tenant [^)]*\)\nreturns jsonb\nlanguage sql\nvolatile[\s\S]*?set "last_used_at" = now\(\)[\s\S]*?interval '1 minute'/,
    );
  });

  it("takes the poll interval from its options", () => {
    const sql = body({ "ai-keys": { options: { pollEvery: 120 } } });

    expect(sql).toContain("interval '120 seconds'");
    expect(() => body({ "ai-keys": { options: { pollEvery: -1 } } })).toThrow(
      /pollEvery/,
    );
  });
});
