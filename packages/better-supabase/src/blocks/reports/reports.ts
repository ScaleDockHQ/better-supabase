import type {
  BlockFields,
  ExtraFields,
  FieldsOf,
} from "../../core/block-fields.ts";
import type { BlockHooks } from "../../core/block-hooks.ts";
import type { BlockTenantOptions } from "../../core/block-tenant.ts";
import type { BlockTransport } from "../../core/block-transport.ts";
import type { ErrorMapper } from "../../core/errors.ts";
import type { IdempotencyClaims } from "../../core/idempotent-write.ts";
import type { Logger } from "../../core/logger.ts";
import type {
  ReportCell,
  ReportCheck,
  ReportDefinition,
  ReportFilterNode,
  ReportMeasure,
  ReportPivot,
} from "../../core/report-definition.ts";
import type { StandardSchemaV1 } from "../../core/standard.ts";
import type { BlockTemporalOptions } from "../shared.ts";

import { blockFields } from "../../core/block-fields.ts";
import {
  instantOf,
  nullableText,
  optionalInstant,
} from "../../core/block-helpers.ts";
import { withBlockHooks } from "../../core/block-hooks.ts";
import { requireTenant } from "../../core/block-tenant.ts";
import { toCsv } from "../../core/csv.ts";
import { dbError } from "../../core/errors.ts";
import { isRecord } from "../../core/guards.ts";
import { idempotentCall } from "../../core/idempotent-write.ts";
import {
  checkReportDefinition,
  measureKey,
  pivotCells,
  reportEntitiesOf,
} from "../../core/report-definition.ts";
import { AsyncResult, ok } from "../../core/result.ts";
import {
  applyTemporal,
  blockCall,
  recordOf,
  recordsOf,
  textOf,
} from "../shared.ts";

/** Who sees a report or a dashboard. */
export type ReportVisibility = "private" | "tenant";

/** A saved report. `F` types the app's extra columns. */
export interface Report<F extends object = Record<never, never>> {
  readonly id: string;
  readonly organizationId: string;
  readonly name: string;
  readonly description: string | undefined;
  readonly entity: string;
  readonly definition: ReportDefinition;
  readonly visibility: ReportVisibility;
  readonly ownerId: string | undefined;
  readonly createdAt: Temporal.Instant;
  readonly updatedAt: Temporal.Instant;
  /** The extra columns, keyed by database name. */
  readonly fields: ExtraFields<F>;
}

export interface SaveReportInput<F extends object = Record<never, never>> {
  readonly name: string;
  readonly definition: ReportDefinition;
  readonly description?: string;
  /** Default `private`. `tenant` needs `reports.manage`. */
  readonly visibility?: ReportVisibility;
  /** Updates this report; without it a new one is saved. */
  readonly id?: string;
  /** The extra columns to set. */
  readonly fields?: Partial<ExtraFields<F>>;
  /**
   * The `updatedAt` you read. With `id`, a report that changed since fails with
   * a `conflict` (`STALE_WRITE`) instead of being overwritten.
   */
  readonly expectedVersion?: Temporal.Instant | undefined;
  /** Makes a retry return the first result (`idempotency` option). */
  readonly idempotencyKey?: string | undefined;
}

/** One column of a run: a grouping or a measure. */
export interface ReportColumnInfo {
  readonly key: string;
  readonly kind: "row" | "column" | "measure";
  readonly field?: string | undefined;
  readonly label: string;
}

/** What a run returns. */
export interface ReportRun {
  readonly entity: string;
  readonly columns: readonly ReportColumnInfo[];
  /** One cell per group. Measures are numbers, or text for min and max. */
  readonly cells: readonly ReportCell[];
  /** The measures over every row the filter matches, ungrouped. */
  readonly totals: Readonly<Record<string, number | string | null>>;
  readonly rowCount: number;
  /** The run found more groups than the limit. */
  readonly truncated: boolean;
  /**
   * Why no row matched, for the empty state: `no_rows` when the caller sees no
   * row of the entity in the tenant at all, `filtered` when the definition's or
   * the run's filters excluded every row. Left out when a row matched.
   */
  readonly empty?: ReportEmptyReason;
}

/** Why a run matched no row: see `ReportRun.empty`. */
export type ReportEmptyReason = "no_rows" | "filtered";

export interface RunReportOptions {
  /** Narrows every group, such as a dashboard's date range. */
  readonly filter?: ReportFilterNode;
}

export type PanelKind =
  | "number"
  | "table"
  | "pivot"
  | "bar"
  | "line"
  | "area"
  | "pie";

/** A dashboard panel: a saved report or an inline definition. */
export interface ReportPanel {
  readonly id: string;
  readonly position: number;
  readonly kind: PanelKind;
  readonly title: string;
  readonly reportId: string | undefined;
  readonly definition: ReportDefinition | undefined;
  readonly options: Readonly<Record<string, unknown>>;
  /** Columns of 12. */
  readonly width: number;
}

export interface ReportPanelInput {
  readonly kind: PanelKind;
  readonly title?: string;
  /** A saved report, or `definition`; not both. */
  readonly reportId?: string;
  readonly definition?: ReportDefinition;
  readonly options?: Readonly<Record<string, unknown>>;
  readonly width?: number;
}

export interface ReportDashboard {
  readonly id: string;
  readonly organizationId: string;
  readonly name: string;
  readonly description: string | undefined;
  readonly visibility: ReportVisibility;
  readonly ownerId: string | undefined;
  readonly createdAt: Temporal.Instant;
  readonly updatedAt: Temporal.Instant;
  readonly panels: readonly ReportPanel[];
}

export interface SaveDashboardInput {
  readonly name: string;
  readonly panels: readonly ReportPanelInput[];
  readonly description?: string;
  readonly visibility?: ReportVisibility;
  readonly id?: string;
  /**
   * The `updatedAt` you read. With `id`, a dashboard that changed since fails
   * with a `conflict` (`STALE_WRITE`) instead of being overwritten.
   */
  readonly expectedVersion?: Temporal.Instant | undefined;
  /** Makes a retry return the first result (`idempotency` option). */
  readonly idempotencyKey?: string | undefined;
}

/** A panel and what running it returned. */
export interface ReportPanelRun extends ReportPanel {
  /** Absent when the caller could not run the panel; see `error`. */
  readonly result: ReportRun | undefined;
  readonly error:
    | { readonly code: string; readonly message: string }
    | undefined;
}

export interface ReportDashboardRun {
  readonly dashboard: Omit<ReportDashboard, "panels">;
  readonly panels: readonly ReportPanelRun[];
}

export type ReportExportFormat = "csv" | "json";

export type ReportExportStatus = "queued" | "running" | "done" | "failed";

export interface ReportExport {
  readonly id: string;
  readonly organizationId: string;
  readonly reportId: string | undefined;
  readonly format: ReportExportFormat;
  readonly status: ReportExportStatus;
  readonly requestedBy: string | undefined;
  readonly rowCount: number | undefined;
  /** An object path in storage, never a URL. */
  readonly filePath: string | undefined;
  readonly error: string | undefined;
  readonly createdAt: Temporal.Instant;
  readonly finishedAt: Temporal.Instant | undefined;
}

export interface RequestExportInput {
  readonly format?: ReportExportFormat;
  /** A saved report, or `definition`; not both. */
  readonly reportId?: string;
  readonly definition?: ReportDefinition;
  readonly filter?: ReportFilterNode;
  /** Makes a retry return the first result (`idempotency` option). */
  readonly idempotencyKey?: string | undefined;
}

/** What the export worker hands the app to store: the rendered file. */
export interface RenderedExport {
  readonly exportId: string;
  readonly format: ReportExportFormat;
  readonly name: string;
  readonly contentType: string;
  readonly body: string;
  readonly rowCount: number;
}

/** The queue the block's export jobs run on. */
export const REPORTS_EXPORT_QUEUE = "reports_export";

export interface ReportsOptions<
  S extends StandardSchemaV1 | undefined = undefined,
>
  extends BlockTemporalOptions, BlockTenantOptions {
  readonly transport: BlockTransport;
  /** The module schema, or its API schema. */
  readonly schema?: string;
  /**
   * The entities reports can run over, as `blocks.reports.options.entities`
   * declares them. `defineBlocks` passes them from `blocks.generated.ts`; with
   * them, `check` validates a definition without a round trip.
   */
  readonly entities?: unknown;
  /** A Standard Schema for the report's extra columns. */
  readonly fields?: S;
  /** `withBlockHooks` hooks around the client's methods. */
  readonly hooks?: NoInfer<BlockHooks<Reports<FieldsOf<S>>>>;
  readonly logger?: Logger;
  readonly mappers?: readonly ErrorMapper[];
  /** Claims `idempotencyKey`s: `createIdempotency(...)`. */
  readonly idempotency?: IdempotencyClaims | undefined;
}

export interface Reports<F extends object = Record<never, never>> {
  /** The declared entities with their columns, for pickers. */
  entities(): AsyncResult<
    readonly {
      readonly key: string;
      readonly label: string | undefined;
      readonly permission: string | undefined;
      readonly columns: Readonly<Record<string, string>>;
    }[]
  >;
  /**
   * Checks a definition against the declared entities and lists every problem
   * with its path. Needs the `entities` option; without it the database checks
   * and reports the first problem.
   */
  check(definition: unknown): AsyncResult<ReportCheck>;
  /** Runs a definition as the caller. */
  run(
    input: RunReportOptions & { readonly definition: ReportDefinition },
  ): AsyncResult<ReportRun>;
  upsert(input: SaveReportInput<F>): AsyncResult<Report<F>>;
  get(id: string): AsyncResult<Report<F> | null>;
  list(options?: {
    readonly entity?: string;
  }): AsyncResult<readonly Report<F>[]>;
  delete(id: string): AsyncResult<boolean>;
  /** Runs a saved report as the caller. */
  runSaved(
    input: RunReportOptions & { readonly id: string },
  ): AsyncResult<ReportRun>;
  upsertDashboard(input: SaveDashboardInput): AsyncResult<ReportDashboard>;
  getDashboard(id: string): AsyncResult<ReportDashboard | null>;
  listDashboards(): AsyncResult<readonly ReportDashboard[]>;
  deleteDashboard(id: string): AsyncResult<boolean>;
  /**
   * Runs every panel as the caller. A panel they may not run answers `error`
   * and the others still run. `filters` maps an entity key to a filter tree.
   */
  runDashboard(input: {
    readonly id: string;
    readonly filters?: Readonly<Record<string, ReportFilterNode>>;
  }): AsyncResult<ReportDashboardRun>;
  /** Queues an export; the job runs as the requester. */
  requestExport(input: RequestExportInput): AsyncResult<ReportExport>;
  getExport(id: string): AsyncResult<ReportExport | null>;
  /**
   * Service role: runs one queued export as its requester, renders the file,
   * hands it to `store` for the object path and marks the export done. A
   * failure marks it failed and returns the failed export.
   */
  runExport(input: {
    readonly id: string;
    readonly store: (file: RenderedExport) => Promise<string>;
  }): AsyncResult<ReportExport>;
  /**
   * A handler for the jobs queue `reports_export`: `jobs.work({ handlers: {
   * reports_export: reports.exportHandler(store) } })`.
   */
  exportHandler(
    store: (file: RenderedExport) => Promise<string>,
  ): (payload: unknown) => Promise<void>;
}

const VISIBILITIES: readonly ReportVisibility[] = ["private", "tenant"];

const visibilityOf = (value: unknown): ReportVisibility =>
  VISIBILITIES.find((known) => known === value) ?? "private";

const PANEL_KINDS: readonly PanelKind[] = [
  "number",
  "table",
  "pivot",
  "bar",
  "line",
  "area",
  "pie",
];

const EXPORT_STATUSES: readonly ReportExportStatus[] = [
  "queued",
  "running",
  "done",
  "failed",
];

function isReportDefinition(
  value: Record<string, unknown>,
): value is Record<string, unknown> & ReportDefinition {
  return (
    typeof value["entity"] === "string" && Array.isArray(value["measures"])
  );
}

function definitionOf(value: unknown): ReportDefinition {
  const row = recordOf(value, "definition");

  if (!isReportDefinition(row)) {
    throw new TypeError(
      "a stored report definition needs an entity and measures",
    );
  }

  return row;
}

function numberOrText(value: unknown): number | string | null {
  if (typeof value === "number") {
    return value;
  }

  if (typeof value === "string") {
    return value;
  }

  return null;
}

function cellOf(value: unknown): ReportCell {
  const row = recordOf(value, "run_report");
  const values = isRecord(row["values"]) ? row["values"] : {};

  return {
    rows: Array.isArray(row["rows"]) ? row["rows"] : [],
    columns: Array.isArray(row["columns"]) ? row["columns"] : [],
    values: Object.fromEntries(
      Object.entries(values).map(([key, entry]) => [key, numberOrText(entry)]),
    ),
  };
}

function runOf(value: unknown): ReportRun {
  const row = recordOf(value, "run_report");
  const totals = isRecord(row["totals"]) ? row["totals"] : {};

  return {
    entity: textOf(row["entity"]),
    columns: recordsOf(row["columns"], "run_report").map((column) => ({
      key: textOf(column["key"]),
      kind:
        column["kind"] === "row" || column["kind"] === "column"
          ? column["kind"]
          : "measure",
      field: nullableText(column["field"]) ?? undefined,
      label: textOf(column["label"]),
    })),
    cells: recordsOf(row["cells"], "run_report").map(cellOf),
    totals: Object.fromEntries(
      Object.entries(totals).map(([key, entry]) => [key, numberOrText(entry)]),
    ),
    rowCount: Number(row["rowCount"]),
    truncated: row["truncated"] === true,
    ...(row["empty"] === "no_rows" || row["empty"] === "filtered"
      ? { empty: row["empty"] }
      : {}),
  };
}

function panelOf(value: unknown): ReportPanel {
  const row = recordOf(value, "report panel");

  return {
    id: textOf(row["id"]),
    position: Number(row["position"]),
    kind: PANEL_KINDS.find((known) => known === row["kind"]) ?? "table",
    title: textOf(row["title"] ?? ""),
    reportId: nullableText(row["reportId"]) ?? undefined,
    definition: isRecord(row["definition"])
      ? definitionOf(row["definition"])
      : undefined,
    options: isRecord(row["options"]) ? row["options"] : {},
    width: Number(row["width"]),
  };
}

function dashboardOf(value: unknown): ReportDashboard {
  const row = recordOf(value, "report dashboard");

  return {
    id: textOf(row["id"]),
    organizationId: textOf(row["organizationId"]),
    name: textOf(row["name"]),
    description: nullableText(row["description"]) ?? undefined,
    visibility: visibilityOf(row["visibility"]),
    ownerId: nullableText(row["ownerId"]) ?? undefined,
    createdAt: instantOf(row["createdAt"]),
    updatedAt: instantOf(row["updatedAt"]),
    panels: recordsOf(row["panels"], "report dashboard").map(panelOf),
  };
}

function exportOf(value: unknown): ReportExport {
  const row = recordOf(value, "report export");
  const rows = row["rowCount"];

  return {
    id: textOf(row["id"]),
    organizationId: textOf(row["organizationId"]),
    reportId: nullableText(row["reportId"]) ?? undefined,
    format: row["format"] === "json" ? "json" : "csv",
    status:
      EXPORT_STATUSES.find((known) => known === row["status"]) ?? "queued",
    requestedBy: nullableText(row["requestedBy"]) ?? undefined,
    rowCount: typeof rows === "number" ? rows : undefined,
    filePath: nullableText(row["filePath"]) ?? undefined,
    error: nullableText(row["error"]) ?? undefined,
    createdAt: instantOf(row["createdAt"]),
    finishedAt: optionalInstant(row["finishedAt"]),
  };
}

function reportOf(value: unknown): Report {
  const row = recordOf(value, "report");

  return {
    id: textOf(row["id"]),
    organizationId: textOf(row["organizationId"]),
    name: textOf(row["name"]),
    description: nullableText(row["description"]) ?? undefined,
    entity: textOf(row["entity"]),
    definition: definitionOf(row["definition"]),
    visibility: visibilityOf(row["visibility"]),
    ownerId: nullableText(row["ownerId"]) ?? undefined,
    createdAt: instantOf(row["createdAt"]),
    updatedAt: instantOf(row["updatedAt"]),
    fields: isRecord(row["fields"]) ? row["fields"] : {},
  };
}

function causeMessage(cause: unknown): string {
  return cause instanceof Error ? cause.message : String(cause);
}

/** The flat rows of a run: one object per cell, groupings then measures. */
export function reportRows(run: ReportRun): Record<string, unknown>[] {
  const rows = run.columns.filter((column) => column.kind === "row");
  const columns = run.columns.filter((column) => column.kind === "column");

  return run.cells.map((cell) => ({
    ...Object.fromEntries(
      rows.map((column, i) => [column.key, cell.rows[i] ?? null]),
    ),
    ...Object.fromEntries(
      columns.map((column, i) => [column.key, cell.columns[i] ?? null]),
    ),
    ...cell.values,
  }));
}

/** A run as CSV: a header of the column labels, then one line per cell. */
export function reportToCsv(run: ReportRun): string {
  const keys = run.columns.map((column) => column.key);

  const labels = new Map(
    run.columns.map((column) => [column.key, column.label]),
  );

  const rows = reportRows(run).map((row) =>
    Object.fromEntries(keys.map((key) => [labels.get(key) ?? key, row[key]])),
  );

  return toCsv(rows, { columns: keys.map((key) => labels.get(key) ?? key) });
}

/** A run's cells as a matrix of rows by columns, for a pivot table. */
export function pivotRun(
  run: ReportRun,
  measures: readonly ReportMeasure[],
): ReportPivot {
  return pivotCells(run.cells, measures);
}

/** The keys of a definition's measures, in order. */
export const measureKeys = (definition: ReportDefinition): readonly string[] =>
  definition.measures.map(measureKey);

/** The `reports` SQL module as typed calls. */
export function createReports<
  S extends StandardSchemaV1 | undefined = undefined,
>(options: ReportsOptions<S>): Reports<FieldsOf<S>> {
  type F = FieldsOf<S>;

  applyTemporal(options);
  const call = blockCall(options.transport, options.schema, options.mappers);
  const tenant = (): AsyncResult<string> => requireTenant(options.tenant);
  const fields: BlockFields<F> = blockFields(options.fields, "report fields");
  const entities = reportEntitiesOf(options.entities);

  const runDefinition = (
    definition: ReportDefinition,
    filter: ReportFilterNode | undefined,
  ): AsyncResult<ReportRun> =>
    tenant().andThen((organizationId) =>
      call(
        "run_report",
        { tenant: organizationId, definition, extra_filter: filter ?? null },
        runOf,
      ),
    );

  const renderExport = (exportId: string, value: unknown): RenderedExport => {
    const row = recordOf(value, "run_report_export");
    const run = runOf(row["result"]);
    const format = row["format"] === "json" ? "json" : "csv";

    return {
      exportId,
      format,
      name: textOf(row["name"]),
      contentType: format === "json" ? "application/json" : "text/csv",
      body:
        format === "json" ? JSON.stringify(reportRows(run)) : reportToCsv(run),
      rowCount: run.rowCount,
    };
  };

  const client: Reports<F> = {
    entities: () =>
      call("report_entities", {}, (value) =>
        recordsOf(value, "report_entities").map((entity) => ({
          key: textOf(entity["key"]),
          label: nullableText(entity["label"]) ?? undefined,
          permission: nullableText(entity["permission"]) ?? undefined,
          columns: Object.fromEntries(
            Object.entries(
              isRecord(entity["columns"]) ? entity["columns"] : {},
            ).map(([name, type]) => [name, textOf(type)]),
          ),
        })),
      ),
    check: (definition) =>
      entities.length > 0
        ? AsyncResult.ok(checkReportDefinition(definition, entities))
        : call(
            "check_report_definition",
            { definition },
            (value): ReportCheck => {
              const row = recordOf(value, "check_report_definition");

              return row["ok"] === true
                ? { ok: true, definition: definitionOf(definition) }
                : {
                    ok: false,
                    issues: recordsOf(
                      row["issues"],
                      "check_report_definition",
                    ).map((issue) => ({
                      path: "",
                      message: textOf(issue["message"]),
                    })),
                  };
            },
          ),
    run: ({ definition, filter }) => runDefinition(definition, filter),
    upsert: (input) =>
      tenant().andThen((organizationId) =>
        fields.args(input.fields).andThen((checked) => {
          const sent = {
            tenant: organizationId,
            name: input.name,
            definition: input.definition,
            visibility: input.visibility ?? "private",
            description: input.description ?? null,
            report_id: input.id ?? null,
            ...(input.expectedVersion === undefined
              ? {}
              : { expected_version: input.expectedVersion.toString() }),
            ...(checked === undefined ? {} : { fields: checked }),
          };

          return idempotentCall({
            claims: options.idempotency,
            key: input.idempotencyKey,
            scope: organizationId,
            name: "save_report",
            args: sent,
            run: () => call("save_report", sent, (value) => value),
            decode: reportOf,
          }).andThen(fields.row);
        }),
      ),
    get: (id) =>
      call("get_report", { report_id: id }, (value) =>
        value === null || value === undefined ? null : reportOf(value),
      ).andThen((report) =>
        report === null ? AsyncResult.ok(null) : fields.row(report),
      ),
    list: (list = {}) =>
      tenant().andThen((organizationId) =>
        call(
          "list_reports",
          { tenant: organizationId, entity: list.entity ?? null },
          (value) => recordsOf(value, "list_reports").map(reportOf),
        ).andThen(fields.rows),
      ),
    delete: (id) => call("delete_report", { report_id: id }, Boolean),
    runSaved: ({ id, filter }) =>
      call(
        "run_saved_report",
        { report_id: id, extra_filter: filter ?? null },
        runOf,
      ),
    upsertDashboard: (input) =>
      tenant().andThen((organizationId) => {
        const sent = {
          tenant: organizationId,
          name: input.name,
          panels: input.panels,
          visibility: input.visibility ?? "private",
          description: input.description ?? null,
          dashboard_id: input.id ?? null,
          ...(input.expectedVersion === undefined
            ? {}
            : { expected_version: input.expectedVersion.toString() }),
        };

        return idempotentCall({
          claims: options.idempotency,
          key: input.idempotencyKey,
          scope: organizationId,
          name: "save_report_dashboard",
          args: sent,
          run: () => call("save_report_dashboard", sent, (value) => value),
          decode: dashboardOf,
        });
      }),
    getDashboard: (id) =>
      call("get_report_dashboard", { dashboard_id: id }, (value) =>
        value === null || value === undefined ? null : dashboardOf(value),
      ),
    listDashboards: () =>
      tenant().andThen((organizationId) =>
        call("list_report_dashboards", { tenant: organizationId }, (value) =>
          recordsOf(value, "list_report_dashboards").map(dashboardOf),
        ),
      ),
    deleteDashboard: (id) =>
      call("delete_report_dashboard", { dashboard_id: id }, Boolean),
    runDashboard: ({ id, filters }) =>
      call(
        "run_report_dashboard",
        { dashboard_id: id, extra_filters: filters ?? null },
        (value): ReportDashboardRun => {
          const row = recordOf(value, "run_report_dashboard");

          const { panels: _panels, ...dashboard } = dashboardOf({
            ...recordOf(row["dashboard"], "run_report_dashboard"),
            panels: [],
          });

          return {
            dashboard,
            panels: recordsOf(row["panels"], "run_report_dashboard").map(
              (panel) => {
                const error = isRecord(panel["error"])
                  ? panel["error"]
                  : undefined;

                return {
                  ...panelOf(panel),
                  result: isRecord(panel["result"])
                    ? runOf(panel["result"])
                    : undefined,
                  error:
                    error === undefined
                      ? undefined
                      : {
                          code: textOf(error["code"]),
                          message: textOf(error["message"]),
                        },
                };
              },
            ),
          };
        },
      ),
    requestExport: (input) =>
      tenant().andThen((organizationId) => {
        const sent = {
          tenant: organizationId,
          format: input.format ?? "csv",
          report_id: input.reportId ?? null,
          definition: input.definition ?? null,
          extra_filter: input.filter ?? null,
        };

        return idempotentCall({
          claims: options.idempotency,
          key: input.idempotencyKey,
          scope: organizationId,
          name: "request_report_export",
          args: sent,
          run: () => call("request_report_export", sent, (value) => value),
          decode: exportOf,
        });
      }),
    getExport: (id) =>
      call("get_report_export", { export_id: id }, (value) =>
        value === null || value === undefined ? null : exportOf(value),
      ),
    runExport: ({ id, store }) =>
      call("run_report_export", { export_id: id }, (value) => value).andThen(
        (value) => {
          const row = recordOf(value, "run_report_export");

          if (!isRecord(row["result"])) {
            // The database marked the export failed or finished already.
            return client
              .getExport(id)
              .andThen((found) =>
                found === null
                  ? AsyncResult.err(
                      dbError("not_found", "No export has this id", {
                        hint: "REPORT_NOT_FOUND",
                      }),
                    )
                  : AsyncResult.ok(found),
              );
          }

          const file = renderExport(id, value);

          const attempt = async (): Promise<
            | { readonly ok: true; readonly data: string }
            | { readonly ok: false; readonly cause: unknown }
          > => {
            try {
              return { ok: true as const, data: await store(file) };
            } catch (cause) {
              return { ok: false as const, cause };
            }
          };

          // A failed store is data here, so the export is marked failed.
          return AsyncResult.from(async () => ok(await attempt())).andThen(
            (stored) =>
              stored.ok
                ? call(
                    "complete_report_export",
                    {
                      export_id: id,
                      file_path: stored.data,
                      row_count: file.rowCount,
                    },
                    exportOf,
                  )
                : call(
                    "fail_report_export",
                    {
                      export_id: id,
                      message: `storing the file failed: ${causeMessage(stored.cause)}`,
                    },
                    exportOf,
                  ),
          );
        },
      ),
    exportHandler: (store) => async (payload) => {
      const exportId = isRecord(payload) ? payload["exportId"] : undefined;

      if (typeof exportId !== "string") {
        throw new TypeError("a reports_export job carries an exportId");
      }

      const done = await client.runExport({ id: exportId, store });

      if (!done.ok) {
        throw new Error(done.error.message);
      }
    },
  };

  return withBlockHooks(client, options.hooks, {
    block: "reports",
    ...(options.logger ? { logger: options.logger } : {}),
  });
}
