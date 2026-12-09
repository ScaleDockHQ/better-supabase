import type { OfflinePack } from "../../src/powersync/index.ts";

import { definePack } from "../../src/powersync/index.ts";

/** The job statuses in order; a merge never moves a job back. */
const STATUS_RANK: readonly unknown[] = [
  "unscheduled",
  "scheduled",
  "en_route",
  "on_site",
  "done",
];

/** The job columns the technician owns; the office owns the rest. */
const TECHNICIAN_COLUMNS: ReadonlySet<string> = new Set([
  "en_route_at",
  "arrived_at",
  "completed_at",
  "completion_note",
]);

/**
 * The example pack: today's jobs for the signed-in technician, with their
 * parts, the task or customer each job is for, the task's checklist, the asset,
 * the worksheet and its template, the signature requests and signatures, and
 * the stocked catalog variants for parts.
 */
export const technicianDay: OfflinePack = definePack({
  apiVersion: 1,
  name: "technician_day",
  parameters: ["from", "to"],
  tables: {
    jobs: {
      table: "dispatch.workOrders",
      where: {
        technician: "user",
        startsAt: { gte: { parameter: "from" }, lt: { parameter: "to" } },
        cancelledAt: { isNull: true },
      },
      // The technician's progress and note win, the office keeps the rest,
      // and the server stamps updated_at.
      conflict: {
        rule: "merge",
        by: "updatedAt",
        merge: ({ local, server }) => {
          const kept = Object.entries(local).filter(([column, value]) =>
            column === "status"
              ? STATUS_RANK.indexOf(value) >
                STATUS_RANK.indexOf(server["status"])
              : TECHNICIAN_COLUMNS.has(column),
          );

          return kept.length === 0 ? undefined : Object.fromEntries(kept);
        },
      },
    },
    parts: {
      table: "dispatch.parts",
      via: { pack: "jobs", on: { workOrder: "id" } },
      conflict: { rule: "append-only" },
    },
    tasks: {
      table: "tasks.items",
      via: {
        pack: "jobs",
        on: { id: "subjectId" },
        where: { subjectType: { equals: "task" } },
      },
    },
    checklist: {
      table: "tasks.checklist",
      via: { pack: "tasks", on: { item: "id" } },
      conflict: { rule: "last-writer-wins", by: "doneAt" },
    },
    customers: {
      table: "contacts.companies",
      via: {
        pack: "jobs",
        on: { id: "subjectId" },
        where: { subjectType: { equals: "company" } },
      },
    },
    assets: {
      table: "assets.assets",
      via: { pack: "jobs", on: { id: "asset" } },
    },
    worksheets: {
      table: "forms.submissions",
      where: { subjectType: { equals: "work_order" } },
      via: { pack: "jobs", on: { subjectId: "id" } },
      conflict: {
        rule: "append-only",
        after: { column: "status", in: ["submitted", "reviewed"] },
      },
    },
    templates: {
      table: "forms.versions",
      via: { pack: "worksheets", on: { id: "version" } },
    },
    signature_requests: {
      table: "signatures.requests",
      where: { subjectType: { equals: "work_order" } },
      via: { pack: "jobs", on: { subjectId: "id" } },
    },
    signatures: {
      table: "signatures.signatures",
      via: { pack: "signature_requests", on: { request: "id" } },
      conflict: { rule: "append-only" },
    },
    catalog: {
      table: "catalog.variants",
      where: { trackInventory: { equals: true } },
    },
  },
});
