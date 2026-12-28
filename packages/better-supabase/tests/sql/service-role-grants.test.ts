import { beforeAll, describe, expect, it } from "vitest";

import type { AnyBlocksConfig } from "../../src/config/blocks.ts";

import { SQL_MODULES } from "../../src/sql/registry.ts";
import { renderBlocks } from "../../src/sql/render.ts";
import { tablePrivileges } from "../fixtures/sql-invariants.ts";

/**
 * `purge_organization` and `data_export_rows` run as the `service_role` that
 * calls them, so a table they reach needs a grant of its own: row level
 * security doesn't stop the role, a missing privilege does (42501).
 */
const NAMES: readonly string[] = Object.keys(SQL_MODULES).filter(
  (name) => name !== "pgtap",
);

/** The options that create a table the defaults leave out. */
const OPTIONS: AnyBlocksConfig = {
  activities: { options: { recordings: true } },
  approvals: { options: { tenantPolicies: true } },
  assets: {
    options: { custody: true, holds: true, owner: { type: "contact" } },
  },
  audit: { options: { restricted: true } },
  billing: { options: { subscriptions: "webhook" } },
  bookings: { options: { recurring: true } },
  catalog: { options: { listings: true } },
  credentials: { options: { certificates: true } },
  drive: { options: { drives: true } },
  imports: {
    options: { pulls: "cursor", mappingProfiles: true, revert: true },
  },
  inventory: { options: { reorder: "variant" } },
  mfa: { options: { signInPolicies: true } },
  observations: { options: { telemetry: { keepFor: "90 days" } } },
  orders: { options: { kitchen: true } },
  permissions: { model: "catalog" },
  promotions: { options: { documents: ["quote", "invoice"] } },
  quotes: { options: { versionLines: true } },
  "stored-value": { options: { products: true } },
  tasks: { options: { identifiers: "project" } },
  usage: {
    options: { history: true, meters: { seats: { kind: "distinct" } } },
  },
};

/**
 * Tables `service_role` can't both read and delete from, on purpose. The purge
 * deletes from none of them, or the first test fails.
 */
const EXEMPT: Readonly<Record<string, string>> = {
  // No tenant or user rows.
  "better_supabase.audited_tables": "which tables are audited",
  "better_supabase.blocks": "which blocks are installed; read only",
  "better_supabase.database_signatures": "only the owner signs the database",
  "better_supabase.declared_defaults": "defaults from the config; read only",
  "better_supabase.http_requests": "the outgoing request log; read only",
  "better_supabase.rate_limit_rules": "written through set_rate_limit",
  "better_supabase.rate_limits": "counters; purge_rate_limits is definer",
  "better_supabase.reserved_slugs": "slugs from the config; read only",
  // The audit log is append-only and outlives the tenant.
  "better_supabase.audit_events": "exported, not purged; read only",
  "better_supabase.audit_events_restricted": "read through definer functions",
  // Behind an option, written by definer functions, and with no `lifecycle` in
  // the module's NAMES yet. Declaring one means granting the table too.
  "better_supabase.asset_custody": "no lifecycle declared",
  "better_supabase.asset_holds": "no lifecycle declared",
  "better_supabase.catalog_listings": "no lifecycle declared",
  "better_supabase.stored_value_products": "no lifecycle declared",
};

interface LifecycleRow {
  readonly table: string;
  readonly purge: boolean;
  readonly exported: boolean;
}

/** The rows of the rendered `data_lifecycle_tables()`. */
const ROW =
  /^\s*(?:select \* from \(values)?\s*\('(?:user|organization)', '([^']+)', '[^']+', '[^']+', (true|false), .*, (true|false)\)/gm;

const lifecycleRows = (sql: string): readonly LifecycleRow[] =>
  [...sql.matchAll(ROW)].map(([, table = "", purge, exported]) => ({
    table,
    purge: purge === "true",
    exported: exported === "true",
  }));

/** The inbox requires the teams block, so it never creates teams of its own. */
const NEVER_CREATED: readonly string[] = [
  "better_supabase.inbox_team_members",
  "better_supabase.inbox_teams",
];

let privileges: ReadonlyMap<string, ReadonlySet<string>>;
let lifecycle: readonly LifecycleRow[];

const can = (table: string, privilege: string): boolean => {
  const held = privileges.get(table);

  return held?.has("all") === true || held?.has(privilege) === true;
};

describe("service_role table grants", { timeout: 60_000 }, () => {
  beforeAll(async () => {
    const sql = renderBlocks(NAMES, { modules: OPTIONS })
      .filter((file) => file.kind !== "test")
      .map((file) => file.contents)
      .join("\n");

    privileges = await tablePrivileges(sql, "service_role");
    lifecycle = lifecycleRows(sql);
  }, 60_000);

  it("lets the purge and the exports reach every table they name", () => {
    const missing = lifecycle
      .filter(({ table }) => privileges.has(table))
      .flatMap(({ table, purge, exported }) => [
        ...(purge || exported ? [[table, "select"] as const] : []),
        ...(purge ? [[table, "delete"] as const] : []),
      ])
      .filter(([table, privilege]) => !can(table, privilege))
      .map(([table, privilege]) => `${table}: no ${privilege}`);

    expect([...new Set(missing)]).toEqual([]);
  });

  it("grants select and delete on every other table, or says why not", () => {
    const lacking = [...privileges.keys()].filter(
      (table) => !can(table, "select") || !can(table, "delete"),
    );

    expect(lacking.toSorted()).toEqual(Object.keys(EXEMPT).toSorted());
  });

  it("renders every table that declares a lifecycle", () => {
    const missing = lifecycle
      .map(({ table }) => table)
      .filter((table) => !privileges.has(table));

    expect([...new Set(missing)].toSorted()).toEqual(NEVER_CREATED);
    expect(lifecycle).not.toEqual([]);
  });
});
