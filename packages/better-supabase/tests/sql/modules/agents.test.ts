import { describe, expect, it } from "vitest";

import type { AnyBlocksConfig } from "../../../src/config/blocks.ts";

import { resolveBlocks } from "../../../src/sql/registry.ts";
import { moduleBody } from "../../../src/sql/render.ts";
import { upgradePlan } from "../../../src/sql/upgrade.ts";

const body = (modules: AnyBlocksConfig = {}) =>
  moduleBody("agents", { modules })!;

describe("agents module", () => {
  it("owns agents, installs, ratings and skills", () => {
    const sql = body();

    for (const table of [
      "agents",
      "agent_installs",
      "agent_ratings",
      "agent_skills",
    ]) {
      expect(sql).toContain(`create table "better_supabase"."${table}" (`);
    }

    expect(sql).toContain("'^[a-z0-9]+(-[a-z0-9]+)*$'");
  });

  it("publishes through ai.share and moderates through ai.moderate", () => {
    const sql = body();

    expect(sql).toContain("'agents.publish'");
    expect(sql).toContain("'agents.moderate'");
    expect(sql).toContain("AGENT_SLUG_TAKEN");
    expect(sql).toContain("AGENT_FORBIDDEN");
  });

  it("defines the store functions", () => {
    const sql = body();

    for (const name of [
      "upsert_agent",
      "publish_agent",
      "purge_agent",
      "get_agent",
      "list_agents",
      "install_agent",
      "rate_agent",
      "set_agent_skills",
    ]) {
      expect(sql).toContain(`function "better_supabase"."${name}"(`);
    }
  });

  it("caps instructions at maxInstructions", () => {
    expect(body({ agents: { options: { maxInstructions: 500 } } })).toContain(
      "500",
    );
  });

  it("needs memberships and permissions", () => {
    const names = resolveBlocks(["agents"]).map((module) => module.name);

    expect(names).toContain("memberships");
    expect(names).toContain("permissions");
    expect(names.at(-1)).toBe("agents");
  });
});

describe("agent versions", () => {
  it("freezes a published agent as a version", () => {
    const sql = body();

    expect(sql).toContain('create table "better_supabase"."agent_versions" (');
    expect(sql).toContain('"published_version" integer');
    expect(sql).toContain(
      'insert into "better_supabase"."agent_versions" ("agent_id", "tenant_id", "version", "snapshot", "published_by")',
    );
  });

  it("shows readers the pinned or published version, owners the draft", () => {
    const sql = body();

    expect(sql).toContain(
      `case when coalesce(v_row."owner_id" = auth.uid(), false) then null else (`,
    );
    expect(sql).toContain("'has_unpublished_changes'");
  });

  it("pins an install to the published version", () => {
    const sql = body();

    expect(sql).toContain(
      'on conflict ("agent_id", "user_id", "tenant_id") do update set "version" = excluded."version"',
    );
    expect(sql).toContain("returning (xmax = 0) into v_new;");
  });

  it("backfills version 1 for published agents on upgrade", () => {
    const module = resolveBlocks(["agents"]).find(
      (entry) => entry.name === "agents",
    );

    expect(module?.version).toBe(3);

    const [plan] = upgradePlan([{ module: "agents", version: 2 }]);
    const sql = plan?.steps.map((step) => step.sql).join("\n") ?? "";

    expect(sql).toContain(
      'create table if not exists "better_supabase"."agent_versions"',
    );
    expect(sql).toContain('set "published_version" = 1');
    expect(sql).toContain(
      'update "better_supabase"."agent_installs" n set "version"',
    );
  });
});
