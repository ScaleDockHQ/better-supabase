import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";

import { BLOCK_MANIFESTS } from "../../src/blocks/registry.ts";
import { statusEventTemplates } from "../../src/blocks/state-machine/events.ts";
import { SQL_MODULES } from "../../src/sql/registry.ts";
import { renderBlocks } from "../../src/sql/render.ts";

const source = (path: string): string =>
  readFileSync(new URL(path, import.meta.url), "utf-8");

/** Every block's event types. */
const MAP_TYPES = [
  ...new Set(BLOCK_MANIFESTS.flatMap((block) => block.events.types)),
];

/** The manifest that owns each SQL module. */
const OWNER = new Map(
  BLOCK_MANIFESTS.flatMap((block) =>
    block.sql.map((module) => [module, block] as const),
  ),
);

/** Rendered with every module, so each optional event path is on. */
const RECORDED = (() => {
  const files = renderBlocks(Object.keys(SQL_MODULES), {
    modules: {
      audit: { options: { restricted: true } },
      bookings: { options: { recurring: true } },
      catalog: { options: { listings: true } },
      assets: { options: { custody: true, holds: true } },
      memberships: { options: { roles: { many: true } } },
      content: { options: { requireApproval: true } },
      activities: { options: { recordings: true } },
      orders: { options: { kitchen: true } },
      passes: { options: { credits: true } },
      drive: { options: { drives: true } },
      imports: { options: { pulls: "cursor", revert: true } },
    },
  });

  // Rendered apart: the drive's document machine changes which state-machine
  // events the render above records.
  const controlled = renderBlocks(Object.keys(SQL_MODULES), {
    modules: { drive: { options: { control: { types: ["sop"] } } } },
  }).filter((file) => file.module === "drive-files");

  const byModule = new Map<string, Set<string>>();

  for (const file of [...files, ...controlled]) {
    // An audit-only event (`ctx.audit`) reaches the audit log, not the outbox.
    for (const match of file.contents.matchAll(
      /(?:emit_event\(|audit_event\(\s*event_type => )'([a-z_.]+)'/g,
    )) {
      const types = byModule.get(file.module) ?? new Set<string>();
      types.add(match[1] ?? "");
      byModule.set(file.module, types);
    }
  }

  return byModule;
})();

/**
 * Events only a module option turns on, and the chat share events, which the
 * share-links file records once that block is installed.
 */
const OPTIONAL = new Set([
  "ai_chat.shared",
  "ai_chat.share_revoked",
  "field_value.viewed",
  "subject.accessed",
  "field_value.deleted",
  "team.restored",
  // Recorded only when blocks.invoices.columns.invoices names archivedAt.
  "invoice.archived",
  // Recorded only when blocks.catalog.columns.variants names a status.
  "product_variant.archived",
  "product_variant.restored",
  // Recorded only with blocks.forms.options.leads.
  "form_submission.converted",
  "invoice.restored",
  "timesheet.rejected",
  "leave_request.rejected",
  "expense_report.rejected",
  "expense.created",
  "expense.submitted",
  "expense.approved",
  "expense.rejected",
  "expense.reimbursed",
  "expense.withdrawn",
  "expense.reopened",
  "expense.reimbursement_reversed",
  "expense.purged",
  "object.uploaded",
  "pipeline.stage_changed",
  "calendar.updated",
  "approval_policy.created",
  "approval_policy.updated",
  "approval_policy.deleted",
  // Recorded only with blocks.maintenance.options.workItems "tasks".
  "maintenance_plan.task_opened",
  "maintenance_plan.task_completed",
  // Recorded only with blocks.inventory.options.closedStatus.
  "purchase_order.closed",
  // Recorded only with blocks.invoices.options.dunningEvidence.
  "invoice.reminder_sent",
  // Recorded only with blocks.invoices.options.standaloneApprovals.
  "purchase_invoice.submitted",
  "purchase_invoice.approved",
  "purchase_invoice.rejected",
  "purchase_invoice.withdrawn",
  // Recorded only with blocks.imports.options.mappingProfiles.
  "import_mapping.created",
  "import_mapping.updated",
  "import_mapping.deleted",
  // Recorded only for a machine that turns lifecycle calls on.
  "*.status_paused",
  "*.status_resumed",
  "*.status_flagged",
  // Recorded dynamically by due-events and subscription access rules.
  "booking.start_reminded",
  "rental.pickup_reminded",
  "rental.return_reminded",
  "subscription.access_granted",
  "subscription.access_revoked",
  "asset.hold_started",
  "asset.hold_ended",
]);

/** `*.status_changed` stands for the event of any machine. */
const records = (types: ReadonlySet<string>, type: string): boolean =>
  type.startsWith("*.")
    ? [...types].some((each) => each.endsWith(type.slice(1)))
    : types.has(type);

const declared = (module: string): string[] =>
  Object.keys(SQL_MODULES[module]?.names?.events ?? {});

describe("SQL module event catalog", () => {
  it("declares the events of every module that records one", () => {
    expect(RECORDED.size).toBeGreaterThan(20);

    const mismatches = [...RECORDED].flatMap(([module, types]) => {
      const catalog = declared(module);

      if (catalog.length === 0) {
        return [`${module}: no catalog`];
      }

      return catalog
        .filter((type) => !records(types, type) && !OPTIONAL.has(type))
        .map((type) => `${module}: ${type} is never recorded`);
    });

    expect(mismatches).toEqual([]);
  });

  it("declares only types in its block's event map", () => {
    const unknown = Object.keys(SQL_MODULES).flatMap((module) => {
      const known = new Set([
        ...(OWNER.get(module)?.events.types ?? []),
        ...(module === "state-machine" ? statusEventTemplates.types : []),
      ]);

      return declared(module)
        .filter((type) => !known.has(type))
        .map((type) => `${module}: ${type}`);
    });

    expect(unknown).toEqual([]);
  });

  it("names events <entity>.<past_verb>, spelled one way", () => {
    const typeName = /^[a-z]+(_[a-z]+)*\.[a-z]+(_[a-z]+)*$/;

    const past =
      /(ed|held|left|paid|set|sent|split|withdrawn|sold|became_overdue)$/;

    expect(
      MAP_TYPES.filter(
        (type) =>
          !typeName.test(type) || !past.test(type) || type.includes("canceled"),
      ),
    ).toEqual([]);
  });

  it("lists every type on the events docs page", () => {
    const docs = source(
      "../../../../apps/docs/content/docs/(reference)/extending/events.mdx",
    );

    expect(MAP_TYPES.filter((type) => !docs.includes(`\`${type}\``))).toEqual(
      [],
    );
  });
});
