import { introspect, run, serializeSnapshot } from "better-supabase/cli";
import { mkdtemp, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { fileURLToPath } from "node:url";
import { Pool } from "pg";
import { afterAll, describe, expect, it } from "vitest";

import { dbUrl, reachable, withLargeApp } from "./stack.ts";

const live = await reachable();
const fixture = fileURLToPath(new URL("..", import.meta.url));

describe("the committed module files", () => {
  // Loading the CLI from source and rendering the app's modules took 22 to
  // 30 s on CI runners in November 2026, so 30 s failed the 0.68.0 release run.
  // The time is one upgrade pass with a cold render cache (2.4 s on a laptop,
  // 0.7 s warm). It took 9.4 s at p95 in 78 runs up to 9 December 2026; since
  // the adoption check reuses the module bodies the render already made, it
  // takes 4 to 6 s on CI, under 80% of its 10 s limit, so the budget no longer
  // lists it.
  it(
    "are what upgrade writes for the config and the provider snapshot",
    { timeout: 120_000 },
    async () => {
      const result = await run(["upgrade", "--check", "--cwd", fixture]);

      expect(result).toMatchObject({ code: 0, stderr: "" });
    },
  );
});

describe.skipIf(!live)("doctor on the installed fixture", () => {
  const pool = new Pool({ connectionString: dbUrl, max: 1 });

  afterAll(() => pool.end());

  it("reports only findings about the fixture's own schema and config", async () => {
    const dir = await mkdtemp(join(tmpdir(), "large-app-doctor-"));

    try {
      await withLargeApp(pool, async (s) => {
        await s.as("service");

        const snapshot = await introspect(s.client, [
          "large_app",
          "better_supabase",
        ]);

        await writeFile(
          join(dir, "snapshot.json"),
          serializeSnapshot(snapshot),
        );
      });

      // BS303 compares the app's generated client with the database; the
      // fixture has no app code to generate. BS700 and BS701 report the
      // host's shared memory, which other local stacks fill, and BS716 the
      // stack folders other checkouts leave on the host.
      const result = await run([
        "doctor",
        "--json",
        "--ignore",
        "BS303,BS700,BS701,BS716",
        "--snapshot",
        join(dir, "snapshot.json"),
        "--cwd",
        fixture,
      ]);

      const { data: report } = JSON.parse(result.stdout) as {
        readonly data: {
          readonly findings: readonly {
            readonly code: string;
            readonly severity: string;
            readonly message: string;
            readonly target?: string;
          }[];
        };
      };

      // Every warning left is about the app's own tables, functions and
      // config, which the fixture keeps as the app wrote them. The shared
      // stack also has the Next.js example's comments and reactions modules,
      // which the fixture doesn't install, so doctor BS213 doesn't know
      // comments.deleted_at is a soft-delete column.
      const warnings: Record<string, string[]> = {};

      for (const finding of report.findings) {
        if (
          finding.severity !== "info" &&
          !(
            finding.code === "BS213" &&
            finding.message.includes("reaction_subject_visible")
          ) &&
          // The attachments upgrade drops the old create_attachment overloads;
          // the schema migration that creates the new one isn't in this project.
          !(
            finding.code === "BS235" &&
            finding.message.includes("create_attachment")
          ) &&
          // The webhook-inbox 8 to 9 upgrade drops the old fail_webhook
          // signature; the schema migration that creates the new one isn't
          // in this project.
          !(
            finding.code === "BS235" && finding.message.includes("fail_webhook")
          ) &&
          // The audit 9 to 10 upgrade drops the old audit() signature; the
          // schema migration that creates the new one isn't in this project.
          !(finding.code === "BS235" && finding.message.includes("audit")) &&
          !(
            finding.code === "BS235" &&
            finding.message.includes("list_schedules")
          ) &&
          // The attachments 8 to 9 upgrade drops the old set_attachment_status
          // signature; the schema migration that creates the new one isn't in
          // this project.
          !(
            finding.code === "BS235" &&
            finding.message.includes("set_attachment_status")
          ) &&
          // The app's policies file replaces the drive block's restrictive
          // tenant scope on file_node on purpose, with the grant branch added.
          !(
            finding.code === "BS371" &&
            finding.message.includes("file_node.bsb_tenant_scope_select")
          ) &&
          // The same replacement, seen by BS722: the drive module and
          // 990_large_app_policies.sql both create that policy, and the
          // policies file loads last on purpose.
          !(
            finding.code === "BS722" &&
            finding.message.includes("file_node.bsb_tenant_scope_select")
          )
        ) {
          (warnings[`${finding.severity} ${finding.code}`] ??= []).push(
            finding.target ?? "",
          );
        }
      }

      for (const targets of Object.values(warnings)) {
        targets.sort();
      }

      expect(warnings).toEqual({
        // The fixture runs no queue worker, so the reminders timer has no handler.
        "warning BS508": ["reminders.schedule()"],
        // The app's member policies on customers and their contacts allow
        // update on a read permission; its column groups are not set up.
        "warning BS362": [
          "large_app.customer_contacts.customer_contacts_member",
          "large_app.customers.customers_member",
        ],
        // The app's schema grants select on every table, including ones it keeps
        // closed to authenticated with no policy.
        "warning BS115": [
          "large_app.audit_log_restricted_details",
          "large_app.contact_profiles",
          "large_app.employees",
          "large_app.field_definitions",
          "large_app.field_options",
          "large_app.field_values",
          "large_app.file_node_grant",
          "large_app.import_runs",
          "large_app.inbound_webhook_events",
          "large_app.inbound_webhooks",
          "large_app.integration_credentials",
          "large_app.organization_number_sequences",
          "large_app.organization_tags",
          "large_app.recurrence_rules",
          "large_app.reminder_deliveries",
          "large_app.reminders",
          "large_app.roles",
          "large_app.share_links",
          "large_app.subject_user_state",
          "large_app.subject_views",
          "large_app.task_tags",
          "large_app.user_roles",
          "large_app.webhook_destination_secrets",
          "large_app.workflow_events",
          "large_app.workflow_runs",
        ],
        // The app's functions keep the default execute for public, and its schema
        // grants usage to anon and authenticated, with no grant naming them.
        "warning BS118": [
          "large_app.authz_actor_may_write()",
          "large_app.authz_can_assign(p_organization uuid, p_role text)",
          "large_app.authz_is_platform(p_permission text)",
          "large_app.authz_organization_ids_with(p_permission text)",
          "large_app.authz_organization_member_ids()",
          "large_app.authz_project_ids_with(p_permission text)",
          "large_app.authz_role_grants(role_scope large_app.scope_type, role_key text)",
          "large_app.authz_role_rank(role_key text)",
          "large_app.create_contact_profile(profile_user uuid)",
          "large_app.seed_organization(organization uuid, creator uuid)",
        ],
        // The app's own tables whose tenant column has no index. Adopted
        // block tables are left to the module.
        "warning BS204": [
          "large_app.customer_contacts.organization_id",
          "large_app.customers.organization_id",
          "large_app.employees.organization_id",
          "large_app.projects.organization_id",
          "large_app.tasks.organization_id",
          "large_app.workflow_runs.organization_id",
        ],
        // The app's int8 ids, with no `int8` codec in the config.
        "warning BS222": [
          "large_app.customer_contacts",
          "large_app.customers",
          "large_app.field_values",
          "large_app.inbound_webhook_events",
          "large_app.workflow_events",
        ],
        // The app's own policies that test membership with `in (select ...)` on a
        // column an index leads with.
        "warning BS246": [
          "large_app.webhook_destinations.webhook_destinations_delete.organization_id",
          "large_app.webhook_destinations.webhook_destinations_insert.organization_id",
          "large_app.webhook_destinations.webhook_destinations_select.organization_id",
          "large_app.webhook_destinations.webhook_destinations_update.organization_id",
        ],
        // The adopt options that keep the app's own token storage, secret column,
        // audit values and event sources.
        "warning BS314": [
          "blocks.audit.options.values",
          "blocks.invitations.options.tokenStorage",
          "blocks.outbox.options.blockSource",
          "blocks.outbox.options.defaultSource",
          "blocks.webhooks.options.secretStorage",
        ],
        // Block columns on tables the app creates itself, left undeclared.
        "warning BS622": [
          "large_app.import_runs.diff",
          "large_app.import_runs.heartbeat_at",
          "large_app.import_runs.lease_expires_at",
          "large_app.import_runs.outcome",
          "large_app.import_runs.plan",
          "large_app.import_runs.staging_closed_at",
          "large_app.notification_recipients.snoozed_until",
          "large_app.webhook_deliveries.read_permission",
          "large_app.webhook_destinations.owner_changed_at",
        ],
        // Two foreign keys to one table whose first columns differ.
        "warning BS630": [
          "large_app.employees",
          "large_app.notification_events",
        ],
        // The app's tables without the audit trigger.
        "error BS315": [
          "large_app.contact_profiles",
          "large_app.customer_contacts",
          "large_app.customers",
          "large_app.employees",
          "large_app.project_members",
          "large_app.projects",
          "large_app.roles",
          "large_app.task_tags",
          "large_app.tasks",
          "large_app.user_roles",
          "large_app.workflow_runs",
        ],
      });
    } finally {
      await rm(dir, { recursive: true, force: true });
    }
  }, 180_000);
});
