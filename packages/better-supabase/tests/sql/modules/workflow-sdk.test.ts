import { describe, expect, it } from "vitest";

import { SQL_MODULES } from "../../../src/sql/registry.ts";
import { renderBlocks } from "../../../src/sql/render.ts";
import { upgradePlan } from "../../../src/sql/upgrade.ts";
import {
  WORKFLOW_PRINCIPAL_KINDS,
  WORKFLOW_SDK_ENGINE,
} from "../../../src/workflow-sdk/engine.ts";

const schemaOf = (config: Parameters<typeof renderBlocks>[1]) =>
  renderBlocks(["workflow-sdk"], config)
    .filter((file) => file.kind === "schema" && file.module === "workflow-sdk")
    .map((file) => file.contents)
    .join("\n");

const dataOf = (config: Parameters<typeof renderBlocks>[1]) =>
  renderBlocks(["workflow-sdk"], config)
    .filter((file) => file.kind === "data" && file.module === "workflow-sdk")
    .map((file) => file.contents)
    .join("\n");

describe("workflow-sdk module", () => {
  it("installs after jobs and access", () => {
    const names = renderBlocks(["workflow-sdk"], {}).map((file) => file.module);

    expect(names.indexOf("queue")).toBeLessThan(names.indexOf("workflow-sdk"));
    expect(names.indexOf("permissions")).toBeLessThan(
      names.indexOf("workflow-sdk"),
    );
  });

  it("keeps a run's tenant only when its actor may run workflows there", () => {
    const sql = schemaOf({});

    const check = sql.indexOf(
      "not coalesce(better_supabase.can_user(v_actor, 'tenant', v_tenant, 'workflows.run'), false)",
    );

    expect(check).toBeGreaterThan(-1);
    expect(sql.indexOf("v_tenant := null;", check)).toBeGreaterThan(check);
    expect(check).toBeLessThan(sql.indexOf('"record_workflow_run"('));
  });

  it("records runs under the engine name and principal kinds the runtime uses", () => {
    const sql = schemaOf({});

    expect(WORKFLOW_SDK_ENGINE).toBe("workflow-sdk");
    expect(sql).toContain("(\n    'workflow-sdk',\n    new.id,");
    expect(sql).toContain(
      "v_principal_kind not in ('user', 'service_principal', 'system', 'external')",
    );
    expect(WORKFLOW_PRINCIPAL_KINDS).toEqual([
      "user",
      "service_principal",
      "system",
      "external",
    ]);
  });

  it("closes the run keys, purge and open hooks to the API roles", () => {
    const sql = schemaOf({});

    expect(sql).toContain("create table workflow.workflow_run_keys");

    for (const fn of [
      "workflow_claim_run_key",
      "workflow_purge_runs",
      "workflow_open_hooks",
    ]) {
      expect(sql).toMatch(
        new RegExp(
          `revoke execute on function "better_supabase"\\."${fn}"\\([^)]*\\) from public, anon, authenticated`,
          "u",
        ),
      );
    }
  });

  it("keys a start on the tenant and the key, with one slot for no tenant", () => {
    const sql = schemaOf({});

    const table = sql.slice(
      sql.indexOf("create table workflow.workflow_run_keys"),
      sql.indexOf("create index workflow_run_keys_run_id_idx"),
    );

    expect(table).toContain("tenant_id text not null default ''");
    expect(table).toContain("primary key (tenant_id, key)");
    expect(table).not.toContain("key text primary key");

    expect(sql).toContain(
      `"workflow_claim_run_key"(run_key text, tenant text default null, stale_after interval default '5 minutes')`,
    );
    expect(sql).toContain(
      "insert into workflow.workflow_run_keys as k (tenant_id, key) values (coalesce(tenant, ''), run_key)",
    );
    expect(sql).toContain("on conflict (tenant_id, key) do update");
    expect(sql).toContain(
      `"workflow_set_run_key"(run_key text, run text, tenant text default null)`,
    );
    expect(sql).toContain(
      `"workflow_release_run_key"(run_key text, tenant text default null)`,
    );

    const bodies = sql.slice(
      sql.indexOf('"workflow_claim_run_key"(run_key text'),
      sql.indexOf("-- Deletes up to batch terminal runs"),
    );

    expect(
      bodies.match(
        /where k\.tenant_id = coalesce\(tenant, ''\) and k\.key = run_key/g,
      ),
    ).toHaveLength(3);
  });

  it("moves an installed key table to the tenant key in the version 11 step", () => {
    expect(SQL_MODULES["workflow-sdk"]?.version).toBe(12);

    const [plan] = upgradePlan([{ module: "workflow-sdk", version: 11 }], {
      modules: {},
    });

    const step = plan?.steps.find((each) => each.from === 11);
    const sql = step?.sql ?? "";

    expect(sql).toContain(
      "alter table workflow.workflow_run_keys add column if not exists tenant_id text not null default '';",
    );
    expect(sql).toContain("r.attributes ->> 'bsb.tenant'");
    expect(sql).toContain(
      "alter table workflow.workflow_run_keys drop constraint if exists workflow_run_keys_pkey;",
    );
    expect(sql).toContain(
      "alter table workflow.workflow_run_keys add constraint workflow_run_keys_pkey primary key (tenant_id, key);",
    );

    for (const old of [
      '"workflow_claim_run_key"(text, interval)',
      '"workflow_set_run_key"(text, text)',
      '"workflow_release_run_key"(text)',
    ]) {
      expect(sql).toContain(
        `drop function if exists "better_supabase".${old};`,
      );
    }
  });

  it("schedules the purge only with a retention", () => {
    expect(dataOf({})).not.toContain("better-supabase-workflow-purge");
    expect(
      dataOf({
        modules: { "workflow-sdk": { options: { retention: "14 days" } } },
      }),
    ).toContain("workflow_purge_runs\"(interval ''14 days'')");
    expect(() =>
      dataOf({
        modules: { "workflow-sdk": { options: { retention: "2 weeks" } } },
      }),
    ).toThrow(/options\.retention/);
  });

  it("rejects a jobs schema, since the jobs functions live in better_supabase", () => {
    expect(() =>
      schemaOf({ modules: { queue: { schema: "queue_app" } } }),
    ).toThrow(/blocks\.queue\.schema/);
  });
});
