import type { Events } from "../../core/event-map.ts";

import { defineEvents, event } from "../../core/event-map.ts";

/** A report or dashboard as its events carry it. */
export interface ReportEventData {
  readonly organizationId: string;
  readonly id: string;
  readonly name: string;
  readonly entity?: string;
  readonly visibility: "private" | "tenant";
}

/** The data of `report.deleted` and `report_dashboard.deleted`. */
export interface ReportDeletedEventData {
  readonly organizationId: string;
  readonly id: string;
}

/** The data of the `report_export.*` events. */
export interface ReportExportEventData {
  readonly organizationId: string;
  readonly id: string;
  readonly reportId: string | null;
  readonly format: "csv" | "json";
  readonly rowCount?: number;
  readonly error?: string;
}

/** The events of the `reports` block: type to data. */
export type ReportsEvents = {
  readonly "report.created": ReportEventData;
  readonly "report.updated": ReportEventData;
  readonly "report.deleted": ReportDeletedEventData;
  readonly "report_dashboard.created": ReportEventData;
  readonly "report_dashboard.updated": ReportEventData;
  readonly "report_dashboard.deleted": ReportDeletedEventData;
  readonly "report_export.requested": ReportExportEventData;
  readonly "report_export.completed": ReportExportEventData;
  readonly "report_export.failed": ReportExportEventData;
};

/** The `reports` block's event types, for its manifest and `onBlockEvent`. */
export const reportsEvents: Events<ReportsEvents> = defineEvents({
  "report.created": event<ReportEventData>(),
  "report.updated": event<ReportEventData>(),
  "report.deleted": event<ReportDeletedEventData>(),
  "report_dashboard.created": event<ReportEventData>(),
  "report_dashboard.updated": event<ReportEventData>(),
  "report_dashboard.deleted": event<ReportDeletedEventData>(),
  "report_export.requested": event<ReportExportEventData>(),
  "report_export.completed": event<ReportExportEventData>(),
  "report_export.failed": event<ReportExportEventData>(),
});
