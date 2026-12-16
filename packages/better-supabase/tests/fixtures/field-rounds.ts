import type { OfflinePack } from "../../src/powersync/index.ts";

import { definePack } from "../../src/powersync/index.ts";

/**
 * The maintenance round: the signed-in technician's open jobs between two
 * times, with the plan that opened each one and its spare parts, the asset, its
 * meters with their readings, and its calibrations. Readings and calibrations
 * are added on the device; a wrong reading is corrected online.
 */
export const maintenanceRound: OfflinePack = definePack({
  apiVersion: 1,
  name: "maintenance_round",
  parameters: ["from", "to"],
  tables: {
    jobs: {
      table: "dispatch.workOrders",
      where: {
        technician: "user",
        startsAt: { gte: { parameter: "from" }, lt: { parameter: "to" } },
        cancelledAt: { isNull: true },
      },
    },
    assets: {
      table: "assets.assets",
      via: { pack: "jobs", on: { id: "asset" } },
    },
    plans: {
      table: "maintenance.plans",
      via: { pack: "jobs", on: { workOrder: "id" } },
    },
    plan_parts: {
      table: "maintenance.parts",
      via: { pack: "plans", on: { plan: "id" } },
    },
    meters: {
      table: "maintenance.meters",
      via: { pack: "jobs", on: { asset: "asset" } },
    },
    readings: {
      table: "maintenance.readings",
      where: { voidedAt: { isNull: true } },
      via: { pack: "meters", on: { meter: "id" } },
      conflict: { rule: "append-only" },
    },
    calibrations: {
      table: "maintenance.calibrations",
      via: { pack: "jobs", on: { asset: "asset" } },
      conflict: { rule: "append-only" },
    },
  },
});

/**
 * The inspection visit: the inspections still to be done that the signed-in
 * user may read, as a member of the team or with `inspections.read`, with their
 * findings, and the checklist the user fills in with its template. Findings are
 * added on the device, and the checklist changes until it is submitted.
 */
export const inspectionVisit: OfflinePack = definePack({
  apiVersion: 1,
  name: "inspection_visit",
  parameters: ["until"],
  tables: {
    inspections: {
      table: "inspections.inspections",
      where: {
        status: { in: ["planned", "in_progress", "reporting"] },
        plannedStart: { lte: { parameter: "until" } },
      },
    },
    findings: {
      table: "inspections.findings",
      via: { pack: "inspections", on: { inspection: "id" } },
      conflict: { rule: "append-only" },
    },
    checklists: {
      table: "forms.submissions",
      via: { pack: "inspections", on: { id: "checklistSubmission" } },
      conflict: {
        rule: "append-only",
        after: { column: "status", in: ["submitted", "accepted"] },
      },
    },
    templates: {
      table: "forms.versions",
      via: { pack: "checklists", on: { id: "version" } },
    },
  },
});
