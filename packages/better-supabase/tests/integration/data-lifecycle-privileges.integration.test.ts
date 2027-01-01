import { readdirSync, readFileSync } from "node:fs";
import { Pool } from "pg";
import { afterAll, describe, expect, it } from "vitest";

import { BlockSession, dbUrl, reachable } from "./block-session.ts";

const live = await reachable();

/** Acme from `supabase/seed.sql`, which has rows in most blocks. */
const TENANT = "00000000-0000-4000-8000-000000000001";

/**
 * Rows whose delete guards refuse every caller but the purge: an append-only
 * document link and print, a line on an approved expense report, and an entry
 * in an approved week.
 */
const GUARDED_ROWS = `
  with member as (
    select user_id from public.memberships where organization_id = '${TENANT}' limit 1
  ), category as (
    insert into better_supabase.expense_categories (tenant_id, key, name)
    values ('${TENANT}', 'purge_test', 'Purge test') returning id
  ), report as (
    insert into better_supabase.expense_reports (tenant_id, user_id, title, currency)
    select '${TENANT}', user_id, 'Purge test', 'EUR' from member returning id
  )
  select report.id as report, category.id as category, member.user_id as member
  from report, category, member
`;

const FIXTURE_SCHEMAS = new URL(
  "../../../../supabase/schemas/_better_supabase/",
  import.meta.url,
);

/**
 * The example app's block manifests, which `data_lifecycle_tables()` reads.
 * Other files commit a render of the blocks without the example's options,
 * which replaces them on the shared stack.
 */
function fixtureManifests(): string {
  const manifests = readdirSync(FIXTURE_SCHEMAS)
    .filter((file) => file.endsWith(".sql"))
    .flatMap(
      (file) =>
        readFileSync(new URL(file, FIXTURE_SCHEMAS), "utf-8").match(
          /create or replace function better_supabase\."block_manifest_\w+"\(\)[\s\S]*?\n\$\$;/g,
        ) ?? [],
    );

  if (manifests.length === 0) {
    throw new Error("The fixture has no block manifests");
  }

  return manifests.join("\n\n");
}

/** Tables an option adds, which the example app doesn't install. */
const OPTION_TABLES = [
  "better_supabase.asset_custody",
  "better_supabase.asset_holds",
  "better_supabase.catalog_listings",
  "better_supabase.stored_value_products",
] as const;

/** Tables the purge clears that no foreign key ties to a purged parent. */
const STANDALONE_TABLES = [
  "better_supabase.import_refs",
  "better_supabase.import_run_issues",
  "better_supabase.order_kitchen_stations",
  "better_supabase.organization_payment_accounts",
  "better_supabase.organization_profiles",
  "better_supabase.subject_views",
] as const;

const STANDALONE_ROWS = [
  `insert into better_supabase.import_refs (tenant_id, kind, key)
   values ($1, 'purge_test', 'purge-test')`,
  `insert into better_supabase.import_run_issues
     (tenant_id, run_id, source, entity, key, kind, code, message)
   values ($1, gen_random_uuid(), 'purge-test', 'order', '1', 'error', 'PURGE_TEST', 'Purge test')`,
  `insert into better_supabase.order_kitchen_stations (tenant_id, key, name)
   values ($1, 'purge_test', 'Purge test')`,
  `insert into better_supabase.organization_payment_accounts (tenant_id, iban)
   values ($1, 'NL91ABNA0417164300') on conflict do nothing`,
  `insert into better_supabase.organization_profiles (tenant_id, vat_id)
   values ($1, 'NL000099998B57') on conflict do nothing`,
  `insert into better_supabase.subject_views
     (tenant_id, subject_type, subject_id, viewer_kind, viewer)
   values ($1, 'purge_test', '1', 'user', 'purge-test')`,
] as const;

/** Tables a cascade would clear anyway, which an export still has to list. */
const CASCADED_TABLES = [
  "better_supabase.activity_note_actions",
  "better_supabase.activity_notes",
  "better_supabase.activity_recordings",
  "better_supabase.activity_transcript_segments",
  "better_supabase.asset_due_checks",
  "better_supabase.asset_identifiers",
  "better_supabase.asset_meter_readings",
  "better_supabase.booking_series",
  "better_supabase.order_kitchen_routes",
  "better_supabase.order_line_preparations",
] as const;

/** One row in each of `CASCADED_TABLES`, with the parents it needs. */
const CASCADED_ROWS = `
  with activity as (
    insert into better_supabase.activities (tenant_id, type, title)
    values ($1, 'call', 'Purge test') returning id
  ), file as (
    insert into better_supabase.ai_files (tenant_id, owner_id, bucket, filename, media_type, byte_size)
    values ($1, $2, 'ai-files', 'call.mp3', 'audio/mpeg', 1) returning id
  ), recording as (
    insert into better_supabase.activity_recordings (tenant_id, activity_id, file_id, filename, media_type)
    select $1, activity.id, file.id, 'call.mp3', 'audio/mpeg' from activity, file returning id
  ), segment as (
    insert into better_supabase.activity_transcript_segments (tenant_id, recording_id, position, starts_ms, ends_ms, text)
    select $1, id, 1, 0, 10, 'Hello' from recording
  ), note as (
    insert into better_supabase.activity_notes (tenant_id, activity_id, summary)
    select $1, id, 'Purge test' from activity
  ), action as (
    insert into better_supabase.activity_note_actions (tenant_id, activity_id, task_id)
    select $1, activity.id, task.id from activity,
      (select id from better_supabase.work_items where tenant_id = $1 limit 1) task
  ), asset as (
    select id from better_supabase.assets where tenant_id = $1 limit 1
  ), due_check as (
    insert into better_supabase.asset_due_checks (tenant_id, asset_id, check_type, interval_days)
    select $1, id, 'purge_test', 30 from asset
  ), identifier as (
    insert into better_supabase.asset_identifiers (tenant_id, asset_id, type, value)
    select $1, id, 'purge_test', 'purge-test' from asset
  ), reading as (
    insert into better_supabase.asset_meter_readings (tenant_id, asset_id, unit, value, read_at)
    select $1, id, 'purge_test', 10, now() from asset
  ), service as (
    insert into better_supabase.booking_services (tenant_id, name, duration)
    values ($1, 'Purge test', interval '30 minutes') returning id
  ), resource as (
    insert into better_supabase.booking_resources (tenant_id, name)
    values ($1, 'Purge test') returning id
  ), series as (
    insert into better_supabase.booking_series (tenant_id, service_id, resource_id, rule, starts_at, tz)
    select $1, service.id, resource.id, '{"freq": "weekly"}', now(), 'UTC' from service, resource
  ), station as (
    insert into better_supabase.order_kitchen_stations (tenant_id, key, name)
    values ($1, 'purge_cascade', 'Purge test') returning id
  ), product as (
    select id from better_supabase.products where tenant_id = $1 limit 1
  ), route as (
    insert into better_supabase.order_kitchen_routes (tenant_id, product_id, station_id)
    select $1, product.id, station.id from product, station
  ), purchase as (
    insert into better_supabase.orders (tenant_id, number, sequence, currency)
    values ($1, 'PURGE-1', 999001, 'EUR') returning id
  ), line as (
    insert into better_supabase.order_lines (tenant_id, order_id, sku, title, quantity)
    select $1, id, 'purge-test', 'Purge test', 1 from purchase returning id, order_id
  )
  insert into better_supabase.order_line_preparations (tenant_id, order_line_id, order_id, station_id)
  select $1, line.id, line.order_id, station.id from line, station
`;

/** Tables that keep an organization's rows after its purge, on purpose. */
const KEPT: Readonly<Record<string, string>> = {
  audit_events: "the audit trail outlives the organization",
  data_exports: "forget_data_exports drops expired exports",
  fiscal_archive: "rows a retention period still holds",
  organization_deletions: "records that the purge ran",
};

/** The block tables that still hold a row of the organization. */
async function tablesLeft(
  s: BlockSession,
  tenant: string,
): Promise<readonly string[]> {
  const { rows: columns } = await s.client.query<{
    table: string;
    column: string;
  }>(
    `select c.relname as table, a.attname as column
     from pg_catalog.pg_class c
     join pg_catalog.pg_attribute a on a.attrelid = c.oid
     where c.relnamespace = 'better_supabase'::regnamespace
       and c.relkind in ('r', 'p') and not c.relispartition
       and a.attname in ('tenant_id', 'organization_id') and not a.attisdropped`,
  );

  const { rows } = await s.client.query<{ table: string }>(
    columns
      .map(
        ({ table, column }) =>
          `(select '${table}' as table from better_supabase."${table}" where "${column}"::text = '${tenant}' limit 1)`,
      )
      .join(" union all "),
  );

  return rows.map(({ table }) => table).toSorted();
}

describe.skipIf(!live)("data lifecycle on every installed block", () => {
  const pool = new Pool({ connectionString: dbUrl, max: 1 });

  afterAll(() => pool.end());

  it("exports and purges every table as service_role", async () => {
    const s = await BlockSession.open(pool);

    try {
      await s.service();
      await s.client.query(fixtureManifests());

      const { rows: seeded } = await s.client.query<{
        report: string;
        category: string;
        member: string;
      }>(GUARDED_ROWS);

      const [seed] = seeded;

      if (!seed) {
        throw new Error("the seeded tenant has no member");
      }

      await s.client.query(
        `insert into better_supabase.expense_lines
           (tenant_id, report_id, category_id, spent_on, description, amount)
         values ($1, $2, $3, current_date, 'Train', 1200)`,
        [TENANT, seed.report, seed.category],
      );
      await s.client.query(
        "update better_supabase.expense_reports set submitted_at = now() where id = $1",
        [seed.report],
      );
      await s.client.query(
        "update better_supabase.expense_reports set approved_at = now() where id = $1",
        [seed.report],
      );
      await s.client.query(
        `insert into better_supabase.document_links
           (tenant_id, source_type, source_id, target_type, target_id)
         values ($1, 'quote', 'purge-test', 'invoice', 'purge-test')`,
        [TENANT],
      );
      await s.client.query(
        `insert into better_supabase.printed_documents
           (tenant_id, document_type, document_id, format_version, format, html_hash, pdf_hash)
         values ($1, 'invoice', 'purge-test', 1, '{}', repeat('a', 64), repeat('b', 64))`,
        [TENANT],
      );
      await s.client.query(
        `insert into better_supabase.time_entries (tenant_id, user_id, started_at, ended_at)
         values ($1, $2, '2024-01-02T09:00:00Z', '2024-01-02T10:00:00Z')`,
        [TENANT, seed.member],
      );
      await s.client.query(
        `insert into better_supabase.timesheets
           (tenant_id, user_id, week, submitted_at, approved_at)
         values ($1, $2, '2024-01-01', now(), now())`,
        [TENANT, seed.member],
      );

      // The tasks block installed again, as facilities. It gets a pipeline of its
      // own because other files commit a pipelines render without that instance.
      await s.client.query(
        `with pipeline as (
           insert into better_supabase.pipelines (tenant_id, subject_type, key, name)
           values ($1, 'maintenance_request', 'purge_test', 'Purge test') returning id
         )
         insert into better_supabase.pipeline_stages
           (tenant_id, pipeline_id, key, name, category, outcome)
         select $1, id, 'todo', 'Todo', 'unstarted', 'open' from pipeline`,
        [TENANT],
      );

      const { rows: requests } = await s.client.query<{ id: string }>(
        `insert into better_supabase.maintenance_requests
           (tenant_id, number, identifier, title)
         values ($1, 990001, 'MR-990001', 'Purge test') returning id`,
        [TENANT],
      );

      await s.client.query(
        `insert into better_supabase.maintenance_request_checklist_items
           (tenant_id, maintenance_request_id, title, rank)
         values ($1, $2, 'Purge test', 'V')`,
        [TENANT, requests[0]?.id],
      );

      for (const insert of STANDALONE_ROWS) {
        await s.client.query(insert, [TENANT]);
      }

      await s.client.query(CASCADED_ROWS, [TENANT, seed.member]);

      await s.client.query(
        `insert into better_supabase.organization_deletions (tenant_id, purge_at)
         values ($1, now() - interval '1 minute')
         on conflict (tenant_id) do update
           set purge_at = excluded.purge_at, cancelled_at = null, purged_at = null`,
        [TENANT],
      );

      const { rows: exports } = await s.client.query<{ id: string }>(
        `insert into better_supabase.data_exports (subject, tenant_id, status)
         values ('organization', $1, 'running') returning id`,
        [TENANT],
      );

      await s.client.query("set local role service_role");

      const { rows: tables } = await s.client.query<{ name: string }>(
        `select name from better_supabase.data_lifecycle_tables()
         where subject = 'organization' and exported and to_regclass(tbl) is not null
         order by name`,
      );

      const failures: string[] = [];

      for (const { name } of tables) {
        await s.client.query("savepoint export_table");

        try {
          await s.client.query(
            "select better_supabase.data_export_rows($1, $2)",
            [exports[0]?.id, name],
          );
        } catch (error) {
          failures.push(`${name}: ${String(error)}`);
          await s.client.query("rollback to savepoint export_table");
        }
      }

      expect(tables.length).toBeGreaterThan(100);
      expect(failures).toEqual([]);
      expect(tables.map(({ name }) => name)).toEqual(
        expect.arrayContaining([...STANDALONE_TABLES]),
      );

      const exported = await s.value<{ rows: { identifier: string }[] }>(
        "better_supabase.data_export_rows($1, 'better_supabase.maintenance_requests')",
        [exports[0]?.id],
      );

      expect(exported.rows.map((row) => row.identifier)).toContain("MR-990001");

      const empty: string[] = [];

      for (const table of CASCADED_TABLES) {
        const page = await s.value<{ rows: unknown[] }>(
          "better_supabase.data_export_rows($1, $2)",
          [exports[0]?.id, table],
        );

        if (page.rows.length === 0) {
          empty.push(table);
        }
      }

      expect(empty).toEqual([]);

      const views = await s.value<{ rows: Record<string, unknown>[] }>(
        "better_supabase.data_export_rows($1, 'better_supabase.subject_views')",
        [exports[0]?.id],
      );

      const view = views.rows.find(
        (row) => row["subject_type"] === "purge_test",
      );

      expect(view).toMatchObject({ viewer_kind: "user", view_count: 1 });
      expect(view).not.toHaveProperty("viewer");

      const purged = await s.value<{ deleted: Record<string, number> }>(
        "better_supabase.purge_organization($1)",
        [TENANT],
      );

      expect(purged.deleted).toMatchObject({
        "better_supabase.document_links": expect.any(Number),
        "better_supabase.expense_lines": expect.any(Number),
        "better_supabase.maintenance_request_checklist_items":
          expect.any(Number),
        "better_supabase.maintenance_requests": expect.any(Number),
        "better_supabase.printed_documents": expect.any(Number),
        "better_supabase.time_entries": expect.any(Number),
        "better_supabase.timesheets": expect.any(Number),
      });

      await s.client.query("reset role");

      const left = await tablesLeft(s, TENANT);

      expect(left.filter((table) => !Object.hasOwn(KEPT, table))).toEqual([]);
    } finally {
      await s.close();
    }
    // Both functions walk every installed table, about 35 s together.
  }, 120_000);

  it("exports and purges the tables behind an option", async () => {
    const s = await BlockSession.open(pool);

    try {
      await s.install(
        [
          "organizations",
          "assets",
          "catalog",
          "stored-value",
          "data-lifecycle",
        ],
        {
          modules: {
            assets: { options: { custody: true, holds: true } },
            catalog: { options: { listings: true } },
            "stored-value": { options: { products: true } },
          },
        },
      );

      const owner = await s.user("option-tables-owner");
      const tenant = await s.organization(owner, {});
      await s.as(owner);

      const asset = await s.value<{ id: string }>(
        "better_supabase.create_asset($1, 'room', 'Room 1')",
        [tenant],
      );

      await s.value(
        "better_supabase.set_asset_custody($1, 'customer', 'guest', 'checkout')",
        [asset.id],
      );
      await s.value(
        "better_supabase.hold_asset($1, tstzrange('2030-04-01', '2030-04-03'), 'rental', 'rental', 'stay-1')",
        [asset.id],
      );
      await s.value(
        "better_supabase.upsert_listing($1, null, jsonb_build_object('title', 'Room 1', 'assetId', $2::text))",
        [tenant, asset.id],
      );

      await s.service();
      await s.client.query(
        `insert into better_supabase.stored_value_products (tenant_id, variant_id, quantity)
         values ($1, gen_random_uuid(), 10)`,
        [tenant],
      );
      await s.client.query(
        `insert into better_supabase.organization_deletions (tenant_id, purge_at)
         values ($1, now() - interval '1 minute')`,
        [tenant],
      );

      const { rows: exports } = await s.client.query<{ id: string }>(
        `insert into better_supabase.data_exports (subject, tenant_id, status)
         values ('organization', $1, 'running') returning id`,
        [tenant],
      );

      await s.client.query("set local role service_role");

      for (const table of OPTION_TABLES) {
        const page = await s.value<{ rows: unknown[] }>(
          "better_supabase.data_export_rows($1, $2)",
          [exports[0]?.id, table],
        );

        expect({ table, rows: page.rows.length }).toEqual({ table, rows: 1 });
      }

      const purged = await s.value<{ deleted: Record<string, number> }>(
        "better_supabase.purge_organization($1)",
        [tenant],
      );

      expect(purged.deleted).toMatchObject(
        Object.fromEntries(OPTION_TABLES.map((table) => [table, 1])),
      );
    } finally {
      await s.close();
    }
  }, 120_000);
});
