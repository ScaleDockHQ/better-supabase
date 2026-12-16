import type { BlockOf } from "../define-block.ts";
import type { MaintenanceEvents } from "./events.ts";

import { defineBlock } from "../define-block.ts";
import { maintenanceEvents } from "./events.ts";
import {
  maintenanceCalibrationListSurface,
  maintenanceMeterListSurface,
  maintenancePlanListSurface,
} from "./lists.ts";
import { createMaintenance } from "./maintenance.ts";
import { maintenanceSqlOptions } from "./options.ts";
import {
  maintenanceCalibrationInputSchema,
  maintenancePlanInputSchema,
} from "./schemas.ts";

/** The `maintenance` block's manifest (ADR 0029). */
export const maintenanceBlock: BlockOf<
  "maintenance",
  typeof createMaintenance,
  MaintenanceEvents
> = defineBlock({
  name: "maintenance",
  sql: ["maintenance"],
  options: { maintenance: maintenanceSqlOptions },
  events: maintenanceEvents,
  schemas: {
    maintenance_plan: { input: maintenancePlanInputSchema },
    maintenance_calibration: { input: maintenanceCalibrationInputSchema },
  },
  create: createMaintenance,
  recipes: [],
  category: "work",
  entities: {
    maintenance_plan: {
      ...maintenancePlanListSurface,
      offline: "pack",
      mutability: "editable",
      emits: {
        create: true,
        update: true,
        archive: true,
        restore: true,
        purge: true,
      },
    },
    maintenance_plan_part: { offline: "pack", mutability: "read-only" },
    maintenance_meter: {
      ...maintenanceMeterListSurface,
      offline: "pack",
      mutability: "append-only",
      emits: { create: false },
    },
    maintenance_meter_reading: {
      offline: "pack",
      mutability: "append-only",
      emits: { create: true },
    },
    maintenance_calibration: {
      ...maintenanceCalibrationListSurface,
      offline: "pack",
      mutability: "append-only",
      emits: { create: true },
    },
  },
  concerns: ["lifecycle", "search"],
  description:
    "Preventive maintenance plans that fall due by time, by a meter or by an RRULE, meter readings, calibration records, and the dispatch work orders the plans open with their spare parts. Technicians and calibrations can require qualifications.",
});
