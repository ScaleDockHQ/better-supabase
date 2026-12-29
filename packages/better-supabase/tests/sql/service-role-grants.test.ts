import { beforeAll, describe, expect, it } from "vitest";

import type { AnyBlocksConfig } from "../../src/config/blocks.ts";
import type { CreatedTable } from "../fixtures/sql-invariants.ts";

import { resolveInstances } from "../../src/config/instances.ts";
import { SQL_MODULES } from "../../src/sql/registry.ts";
import { renderBlocks } from "../../src/sql/render.ts";
import { createdTables } from "../fixtures/sql-invariants.ts";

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
  "better_supabase.declared_defaults": "defaults from the config; read only",
  "better_supabase.http_requests": "the outgoing request log; read only",
  "better_supabase.rate_limit_rules": "written through set_rate_limit",
  "better_supabase.rate_limits": "counters; purge_rate_limits is definer",
  "better_supabase.reserved_slugs": "slugs from the config; read only",
  // The audit log is append-only and outlives the tenant.
  "better_supabase.audit_events": "exported, not purged; read only",
  "better_supabase.audit_events_restricted": "read through definer functions",
};

/**
 * The tasks block installed twice, so the tables of a renamed instance are held
 * to the same rules as the block's own.
 */
const INSTANCES = resolveInstances({
  tasks: OPTIONS["tasks"] ?? {},
  facilities: {
    block: "tasks",
    entities: { task: "maintenance_request", project: "maintenance_project" },
  },
});

/** The names a tenant column has in the modules. */
const TENANT_COLUMNS: readonly string[] = ["tenant_id", "organization_id"];

/**
 * Tables with a tenant column that `data_lifecycle_tables()` leaves out, so an
 * organization's export misses their rows. A cascade reason holds only while
 * the parent is purged; an entry that says rows stay is a gap to close by
 * declaring a `lifecycle`.
 */
const UNLISTED: Readonly<Record<string, string>> = {
  // The deletion's own records.
  "better_supabase.data_exports": "forget_data_exports drops expired exports",
  "better_supabase.legal_holds": "an active hold refuses the purge",
  "better_supabase.organization_deletions": "records that the purge ran",
  // Deleted with a parent row that the purge deletes, but not exported.
  "better_supabase.activity_note_actions": "cascades from activities",
  "better_supabase.activity_notes": "cascades from activities",
  "better_supabase.activity_recordings": "cascades from activities",
  "better_supabase.activity_transcript_segments":
    "cascades from activity_recordings",
  "better_supabase.asset_due_checks": "cascades from assets",
  "better_supabase.asset_identifiers": "cascades from assets",
  "better_supabase.asset_meter_readings": "cascades from assets",
  "better_supabase.booking_series": "cascades from booking_resources",
  "better_supabase.order_kitchen_routes": "cascades from products",
  "better_supabase.order_line_preparations": "cascades from orders",
  // Settings and logs of the platform and the workflow engine.
  "better_supabase.rate_limit_rules": "limits written through set_rate_limit",
  "workflow.eve_sessions": "a copy of the engine's sessions",
  "workflow.workflow_run_keys": "deleted with the workflow run",
  // No lifecycle declared yet, and nothing else deletes them.
  "better_supabase.import_refs": "rows stay after a purge",
  "better_supabase.import_run_issues": "rows stay after a purge",
  "better_supabase.order_kitchen_stations": "rows stay after a purge",
  "better_supabase.organization_payment_accounts": "rows stay after a purge",
  "better_supabase.organization_profiles": "rows stay after a purge",
  "better_supabase.subject_views": "rows stay after a purge",
};

interface LifecycleRow {
  readonly subject: string;
  readonly table: string;
  readonly purge: boolean;
  readonly exported: boolean;
}

/** The rows of the rendered `data_lifecycle_tables()`. */
const ROW =
  /^\s*(?:select \* from \(values)?\s*\('(user|organization)', '([^']+)', '[^']+', '[^']+', (true|false), .*, (true|false)\)/gm;

const lifecycleRows = (sql: string): readonly LifecycleRow[] =>
  [...sql.matchAll(ROW)].map(
    ([, subject = "", table = "", purge, exported]) => ({
      subject,
      table,
      purge: purge === "true",
      exported: exported === "true",
    }),
  );

/** The inbox requires the teams block, so it never creates teams of its own. */
const NEVER_CREATED: readonly string[] = [
  "better_supabase.inbox_team_members",
  "better_supabase.inbox_teams",
];

let tables: ReadonlyMap<string, CreatedTable>;
let lifecycle: readonly LifecycleRow[];

const can = (table: string, privilege: string): boolean => {
  const held = tables.get(table)?.privileges;

  return held?.has("all") === true || held?.has(privilege) === true;
};

describe("service_role table grants", { timeout: 60_000 }, () => {
  beforeAll(async () => {
    const sql = renderBlocks(NAMES, { modules: OPTIONS, instances: INSTANCES })
      .filter((file) => file.kind !== "test")
      .map((file) => file.contents)
      .join("\n");

    tables = await createdTables(sql, "service_role");
    lifecycle = lifecycleRows(sql);
  }, 60_000);

  it("lets the purge and the exports reach every table they name", () => {
    const missing = lifecycle
      .filter(({ table }) => tables.has(table))
      .flatMap(({ table, purge, exported }) => [
        ...(purge || exported ? [[table, "select"] as const] : []),
        ...(purge ? [[table, "delete"] as const] : []),
      ])
      .filter(([table, privilege]) => !can(table, privilege))
      .map(([table, privilege]) => `${table}: no ${privilege}`);

    expect([...new Set(missing)]).toEqual([]);
  });

  it("grants select and delete on every other table, or says why not", () => {
    const lacking = [...tables.keys()].filter(
      (table) => !can(table, "select") || !can(table, "delete"),
    );

    expect(lacking.toSorted()).toEqual(Object.keys(EXEMPT).toSorted());
  });

  it("lists every table with a tenant column, or says why not", () => {
    const listed = new Set(
      lifecycle
        .filter(({ subject }) => subject === "organization")
        .map(({ table }) => table),
    );

    const unlisted = [...tables]
      .filter(([, { columns }]) =>
        TENANT_COLUMNS.some((column) => columns.has(column)),
      )
      .map(([table]) => table)
      .filter((table) => !listed.has(table));

    expect(unlisted.toSorted()).toEqual(Object.keys(UNLISTED).toSorted());
  });

  it("renders every table that declares a lifecycle", () => {
    const missing = lifecycle
      .map(({ table }) => table)
      .filter((table) => !tables.has(table));

    expect([...new Set(missing)].toSorted()).toEqual(NEVER_CREATED);
    expect(lifecycle).not.toEqual([]);
  });
});
