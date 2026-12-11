import type { BlockOf } from "../define-block.ts";
import type { ReportsEvents } from "./events.ts";

import { defineBlock } from "../define-block.ts";
import { reportsEvents } from "./events.ts";
import { reportsSqlOptions } from "./options.ts";
import { createReports } from "./reports.ts";

/** The `reports` block's manifest (ADR 0029). */
export const reportsBlock: BlockOf<
  "reports",
  typeof createReports,
  ReportsEvents
> = defineBlock({
  name: "reports",
  sql: ["reports"],
  options: { reports: reportsSqlOptions },
  events: reportsEvents,
  create: createReports,
  category: "admin",
  entities: {
    report: {
      mutability: "editable",
      expectedVersion: true,
      idempotent: ["create"],
      emits: { create: true, update: true, delete: true },
    },
    report_dashboard: {
      mutability: "editable",
      expectedVersion: true,
      idempotent: ["create"],
      emits: { create: true, update: true, delete: true },
    },
    report_panel: { mutability: "read-only" },
    report_export: {
      mutability: "state-machine",
      idempotent: ["create"],
      emits: { create: true },
    },
  },
  concerns: ["lifecycle"],
  description:
    "Report definitions as plain JSON over declared entities (filter tree, row and column groupings with date buckets, measures, sort, limit), compiled to SQL that runs with the caller's row level security, pivots, dashboards of number cards and charts, and exports through the queue that run as the requester.",
  recipes: [],
});
