import { describe, expect, it } from "vitest";

import type { AnyBlocksConfig } from "../../../src/config/blocks.ts";

import { moduleBody, renderBlocks } from "../../../src/sql/render.ts";

const body = (modules: AnyBlocksConfig = {}) =>
  moduleBody("prompts", { modules })!;

describe("prompts module", () => {
  it("owns the version and label tables, service role only", () => {
    const sql = body();

    expect(sql).toContain('create table "better_supabase"."prompt_versions" (');
    expect(sql).toContain('create table "better_supabase"."prompt_labels" (');
    expect(sql).not.toMatch(/to authenticated/);

    for (const name of [
      "create_prompt_version",
      "get_prompt",
      "set_prompt_label",
      "list_prompt_versions",
    ]) {
      expect(sql).toMatch(
        new RegExp(
          `revoke execute on function "better_supabase"."${name}"\\([^)]*\\) from public, anon, authenticated`,
        ),
      );
    }
  });

  it("numbers versions under a lock per tenant and name", () => {
    expect(body()).toContain("pg_advisory_xact_lock");
  });

  it("caps the template size", () => {
    expect(body({ prompts: { options: { maxBytes: 2048 } } })).toContain(
      "<= 2048",
    );
    expect(() => body({ prompts: { options: { maxBytes: 0 } } })).toThrow(
      /maxBytes/,
    );
  });
});

describe("prompts config and label events", () => {
  it("stores a config object per version", () => {
    const sql = body();

    expect(sql).toMatch(/"config" jsonb not null default '\{\}'::jsonb/);
    expect(sql).toContain("config jsonb default null, actor uuid default null");
  });

  const rendered = (names: readonly string[]): string =>
    renderBlocks(names, {
      modules: Object.fromEntries(names.map((name) => [name, {}])),
    }).find((file) => file.module === "prompts")?.contents ?? "";

  it("records prompt_label.changed with the actor when a label moves", () => {
    const sql = rendered(["outbox", "prompts"]);

    expect(sql).toContain("'prompt_label.changed'");
    expect(sql).toContain("'previousVersion', v_previous");
    expect(sql).toContain("'actorId', set_prompt_label.actor::text");
    expect(sql).toContain(
      "if v_previous is distinct from v_label_version then",
    );
  });
});
