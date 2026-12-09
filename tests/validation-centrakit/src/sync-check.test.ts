import { introspect, run, serializeSnapshot } from "better-supabase/cli";
import { mkdtemp, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { fileURLToPath } from "node:url";
import { Pool } from "pg";
import { afterAll, describe, expect, it } from "vitest";

import { dbUrl, reachable, withCentraKit } from "./stack.ts";

const live = await reachable();
const fixture = fileURLToPath(new URL("..", import.meta.url));

describe("the committed module files", () => {
  // Loading the CLI from source and rendering CentraKit's modules took 22 to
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

  it("reports only findings about CentraKit's own schema and config", async () => {
    const dir = await mkdtemp(join(tmpdir(), "centrakit-doctor-"));

    try {
      await withCentraKit(pool, async (s) => {
        await s.as("service");

        const snapshot = await introspect(s.client, [
          "centrakit",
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

      // Every warning left is about CentraKit's own tables, functions and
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
          // CentraKit's policies file replaces the drive block's restrictive
          // tenant scope on file_node on purpose, with the grant branch added.
          !(
            finding.code === "BS371" &&
            finding.message.includes("file_node.bsb_tenant_scope_select")
          ) &&
          // The same replacement, seen by BS722: the drive module and
          // 990_centrakit_policies.sql both create that policy, and the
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
        // CentraKit's member policies on customers and their contacts allow
        // update on a read permission; its column groups are not set up.
        "warning BS362": [
          "centrakit.customer_contacts.customer_contacts_member",
          "centrakit.customers.customers_member",
        ],
        // CentraKit's schema grants select on every table, including ones it keeps
        // closed to authenticated with no policy.
        "warning BS115": [
          "centrakit.audit_log_restricted_details",
          "centrakit.contact_profiles",
          "centrakit.employees",
          "centrakit.field_definitions",
          "centrakit.field_options",
          "centrakit.field_values",
          "centrakit.file_node_grant",
          "centrakit.import_runs",
          "centrakit.inbound_webhook_events",
          "centrakit.inbound_webhooks",
          "centrakit.integration_credentials",
          "centrakit.organization_number_sequences",
          "centrakit.organization_tags",
          "centrakit.recurrence_rules",
          "centrakit.reminder_deliveries",
          "centrakit.reminders",
          "centrakit.roles",
          "centrakit.share_links",
          "centrakit.subject_user_state",
          "centrakit.subject_views",
          "centrakit.task_tags",
          "centrakit.user_roles",
          "centrakit.webhook_destination_secrets",
          "centrakit.workflow_events",
          "centrakit.workflow_runs",
        ],
        // CentraKit's functions keep the default execute for public, and its schema
        // grants usage to anon and authenticated, with no grant naming them.
        "warning BS118": [
          "centrakit.authz_actor_may_write()",
          "centrakit.authz_can_assign(p_organization uuid, p_role text)",
          "centrakit.authz_is_platform(p_permission text)",
          "centrakit.authz_organization_ids_with(p_permission text)",
          "centrakit.authz_organization_member_ids()",
          "centrakit.authz_project_ids_with(p_permission text)",
          "centrakit.authz_role_grants(role_scope centrakit.scope_type, role_key text)",
          "centrakit.authz_role_rank(role_key text)",
          "centrakit.create_contact_profile(profile_user uuid)",
          "centrakit.seed_organization(organization uuid, creator uuid)",
        ],
        // CentraKit's own tables whose tenant column has no index. Adopted
        // block tables are left to the module.
        "warning BS204": [
          "centrakit.customer_contacts.organization_id",
          "centrakit.customers.organization_id",
          "centrakit.employees.organization_id",
          "centrakit.projects.organization_id",
          "centrakit.tasks.organization_id",
          "centrakit.workflow_runs.organization_id",
        ],
        // CentraKit's int8 ids, with no `int8` codec in the config.
        "warning BS222": [
          "centrakit.customer_contacts",
          "centrakit.customers",
          "centrakit.field_values",
          "centrakit.inbound_webhook_events",
          "centrakit.workflow_events",
        ],
        // CentraKit's own policies that test membership with `in (select ...)` on a
        // column an index leads with.
        "warning BS246": [
          "centrakit.webhook_destinations.webhook_destinations_delete.organization_id",
          "centrakit.webhook_destinations.webhook_destinations_insert.organization_id",
          "centrakit.webhook_destinations.webhook_destinations_select.organization_id",
          "centrakit.webhook_destinations.webhook_destinations_update.organization_id",
        ],
        // The adopt options that keep CentraKit's own token storage, secret column,
        // audit values and event sources.
        "warning BS314": [
          "blocks.audit.options.values",
          "blocks.invitations.options.tokenStorage",
          "blocks.outbox.options.blockSource",
          "blocks.outbox.options.defaultSource",
          "blocks.webhooks.options.secretStorage",
        ],
        // Block columns on tables CentraKit creates itself, left undeclared.
        "warning BS622": [
          "centrakit.import_runs.diff",
          "centrakit.import_runs.heartbeat_at",
          "centrakit.import_runs.lease_expires_at",
          "centrakit.import_runs.outcome",
          "centrakit.import_runs.plan",
          "centrakit.notification_recipients.snoozed_until",
        ],
        // Two foreign keys to one table whose first columns differ.
        "warning BS630": [
          "centrakit.employees",
          "centrakit.notification_events",
        ],
        // CentraKit's tables without the audit trigger.
        "error BS315": [
          "centrakit.contact_profiles",
          "centrakit.customer_contacts",
          "centrakit.customers",
          "centrakit.employees",
          "centrakit.project_members",
          "centrakit.projects",
          "centrakit.roles",
          "centrakit.task_tags",
          "centrakit.tasks",
          "centrakit.user_roles",
          "centrakit.workflow_runs",
        ],
      });
    } finally {
      await rm(dir, { recursive: true, force: true });
    }
  }, 180_000);
});
