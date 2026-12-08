import { Client } from "pg";
import { afterAll, beforeAll, describe, expect, it } from "vitest";

import type { AuthorizationProvider } from "../../src/config/index.ts";

import { providerCalls } from "../../src/cli/doctor/provider-calls.ts";
import { stackDbUrl } from "./stack-env.ts";

// SAFETY: the matcher reads only `functions` and `tenantScope`.
const provider = {
  tenantScope: "organization",
  functions: {
    idsWith: "bsb_calls.permitted_{scope}_ids_by_permission({permission})",
    isPlatform: "bsb_calls.is_platform({permission})",
  },
} as unknown as AuthorizationProvider;

// Each policy is written the way a schema file writes it; Postgres stores the
// deparsed text that doctor reads back from `pg_policies.qual`.
const POLICIES = {
  in: "organization_id in (select bsb_calls.permitted_organization_ids_by_permission('asset.read'))",
  array:
    "organization_id = any(array(select bsb_calls.permitted_organization_ids_by_permission('asset.read')))",
  varchar:
    "organization_id in (select bsb_calls.permitted_organization_ids_by_permission('asset.read'::varchar))",
  parenthesized:
    "organization_id in (select bsb_calls.permitted_organization_ids_by_permission((('asset.read'))))",
};

describe("providerCalls on live pg_policies.qual", () => {
  const client = new Client({ connectionString: stackDbUrl() });
  const qual = new Map<string, string>();

  beforeAll(async () => {
    await client.connect();
    await client.query("begin");
    await client.query(`
      create schema bsb_calls;
      create function bsb_calls.permitted_organization_ids_by_permission(permission text)
        returns setof uuid language sql stable as 'select null::uuid where false';
      create table bsb_calls.assets (id uuid primary key, organization_id uuid not null);
      alter table bsb_calls.assets enable row level security;
    `);

    for (const [name, using] of Object.entries(POLICIES)) {
      await client.query(
        `create policy "${name}" on bsb_calls.assets for select using (${using})`,
      );
    }

    const { rows } = await client.query<{ policyname: string; qual: string }>(
      "select policyname, qual from pg_policies where schemaname = 'bsb_calls'",
    );

    for (const row of rows) {
      qual.set(row.policyname, row.qual);
    }
  });

  afterAll(async () => {
    await client.query("rollback");
    await client.end();
  });

  it.each(Object.keys(POLICIES))("reads the key of the %s policy", (name) => {
    expect(providerCalls(provider, qual.get(name) ?? "")).toEqual([
      { key: "asset.read", scope: "organization" },
    ]);
  });
});
