import type {
  BlockFields,
  ExtraFields,
  FieldsOf,
} from "../../core/block-fields.ts";
import type { BlockHooks } from "../../core/block-hooks.ts";
import type { BlockTenantOptions } from "../../core/block-tenant.ts";
import type { BlockTransport } from "../../core/block-transport.ts";
import type { ErrorMapper } from "../../core/errors.ts";
import type { Logger } from "../../core/logger.ts";
import type { AsyncResult } from "../../core/result.ts";
import type { StandardSchemaV1 } from "../../core/standard.ts";
import type { BlockTemporalOptions } from "../shared.ts";

import { blockFields } from "../../core/block-fields.ts";
import { optionalPlainDateOf, plainDateOf } from "../../core/block-helpers.ts";
import { withBlockHooks } from "../../core/block-hooks.ts";
import { requireTenant } from "../../core/block-tenant.ts";
import { isRecord } from "../../core/guards.ts";
import {
  applyTemporal,
  blockCall,
  recordOf,
  recordsOf,
  requiredInstant,
  textOf,
} from "../shared.ts";

export type SickLeaveStatus = "open" | "recovered";

export interface SickLeaveOptions<
  S extends StandardSchemaV1 | undefined = undefined,
>
  extends BlockTemporalOptions, BlockTenantOptions {
  readonly transport: BlockTransport;
  /**
   * The module schema, or its API schema: `defineBlocks` passes it from
   * `blocks.generated.ts`.
   */
  readonly schema?: string;
  /**
   * A Standard Schema for the case's extra columns (columns the app's schema
   * files add to the table), keyed by database name.
   */
  readonly fields?: S;
  /** `withBlockHooks` hooks around the client's methods. */
  readonly hooks?: NoInfer<BlockHooks<SickLeave<FieldsOf<S>>>>;
  /** Receives the errors `after` hooks throw. Default: `console`. */
  readonly logger?: Logger;
  readonly mappers?: readonly ErrorMapper[];
}

/** What `report` takes. */
export interface ReportSickInput<F extends object = Record<never, never>> {
  /** Default: the caller. Another person needs `sick_leave.manage`. */
  readonly userId?: string;
  /** Default: today. */
  readonly startedOn?: Temporal.PlainDate;
  readonly expectedReturnOn?: Temporal.PlainDate;
  /**
   * How much of the person's work is out, in basis points. Default 10000,
   * fully.
   */
  readonly absenceBps?: number;
  /** Logistics only, such as how to reach the person; never a diagnosis. */
  readonly note?: string;
  readonly fields?: ExtraFields<F>;
}

/** One change to a case, as it stood on a day. */
export interface SickLeaveUpdate {
  readonly on: Temporal.PlainDate;
  readonly absenceBps: number;
  readonly expectedReturnOn?: Temporal.PlainDate;
  readonly note?: string;
}

/** An absence through illness. `F` types the extra columns. */
export interface SickLeaveCase<F extends object = Record<never, never>> {
  readonly id: string;
  readonly organizationId: string;
  readonly userId: string;
  readonly startedOn: Temporal.PlainDate;
  readonly expectedReturnOn?: Temporal.PlainDate;
  readonly returnedOn?: Temporal.PlainDate;
  readonly status: SickLeaveStatus;
  readonly absenceBps: number;
  readonly note?: string;
  readonly reportedBy?: string;
  readonly updates: readonly SickLeaveUpdate[];
  readonly fields: F;
  readonly createdAt: Temporal.Instant;
  readonly updatedAt: Temporal.Instant;
}

/** How long a case lasts. */
export interface SickLeaveDays {
  readonly caseId: string;
  readonly calendarDays: number;
  /** Monday to Friday, less the public holidays. */
  readonly workingDays: number;
  readonly publicHolidays: number;
}

/** The `sick-leave` SQL module as typed calls. `F` types the extra columns. */
export interface SickLeave<F extends object = Record<never, never>> {
  /**
   * Reports a person sick. A person has one open case. Needs
   * `sick_leave.report` for oneself, else `sick_leave.manage`.
   */
  report(input?: ReportSickInput<F>): AsyncResult<SickLeaveCase<F>>;
  /**
   * Changes an open case: the share of work out and the expected return, as of
   * a day.
   */
  update(input: {
    readonly caseId: string;
    readonly absenceBps?: number;
    readonly expectedReturnOn?: Temporal.PlainDate;
    readonly note?: string;
    /** Default today. */
    readonly on?: Temporal.PlainDate;
  }): AsyncResult<SickLeaveCase<F>>;
  /** Closes an open case: the person is back on `returnedOn` (default today). */
  recover(input: {
    readonly caseId: string;
    readonly returnedOn?: Temporal.PlainDate;
  }): AsyncResult<SickLeaveCase<F>>;
  get(caseId: string): AsyncResult<SickLeaveCase<F>>;
  /** Newest first. Needs `sick_leave.read`; a person lists their own without it. */
  list(options?: {
    readonly status?: SickLeaveStatus;
    readonly userId?: string;
  }): AsyncResult<readonly SickLeaveCase<F>[]>;
  /** Calendar and working days of a case, net of a country's public holidays. */
  days(input: {
    readonly caseId: string;
    readonly country?: string;
    readonly region?: string;
  }): AsyncResult<SickLeaveDays>;
}

function optional<K extends string, V>(
  key: K,
  value: V | undefined,
): { readonly [P in K]?: V } {
  // SAFETY: a one-key object literal for the key the caller names.
  return (value === undefined ? {} : { [key]: value }) as {
    readonly [P in K]?: V;
  };
}

function optionalText(value: unknown): string | undefined {
  return typeof value === "string" ? value : undefined;
}

function caseOf(value: unknown, fn: string): SickLeaveCase {
  const row = recordOf(value, fn);

  return {
    id: textOf(row["id"]),
    organizationId: textOf(row["organizationId"]),
    userId: textOf(row["userId"]),
    startedOn: plainDateOf(row["startedOn"]),
    // SAFETY: the SQL check constraint limits status to these values.
    status: textOf(row["status"]) as SickLeaveStatus,
    absenceBps: Number(row["absenceBps"]),
    updates: recordsOf(row["updates"], fn).map((update) => ({
      on: plainDateOf(update["on"]),
      absenceBps: Number(update["absenceBps"]),
      ...optional(
        "expectedReturnOn",
        optionalPlainDateOf(update["expectedReturnOn"]),
      ),
      ...optional("note", optionalText(update["note"])),
    })),
    fields: isRecord(row["fields"]) ? row["fields"] : {},
    createdAt: requiredInstant(row["createdAt"], "createdAt"),
    updatedAt: requiredInstant(row["updatedAt"], "updatedAt"),
    ...optional(
      "expectedReturnOn",
      optionalPlainDateOf(row["expectedReturnOn"]),
    ),
    ...optional("returnedOn", optionalPlainDateOf(row["returnedOn"])),
    ...optional("note", optionalText(row["note"])),
    ...optional("reportedBy", optionalText(row["reportedBy"])),
  };
}

/** The `sick-leave` SQL module as typed calls. */
export function createSickLeave<
  S extends StandardSchemaV1 | undefined = undefined,
>(options: SickLeaveOptions<S>): SickLeave<FieldsOf<S>> {
  type F = FieldsOf<S>;

  applyTemporal(options);
  const call = blockCall(options.transport, options.schema, options.mappers);
  const tenant = (): AsyncResult<string> => requireTenant(options.tenant);

  const sickCase =
    (fn: string) =>
    (value: unknown): SickLeaveCase =>
      caseOf(value, fn);

  const fields: BlockFields<F> = blockFields(
    options.fields,
    "sick leave case fields",
  );

  const client: SickLeave<F> = {
    report: (input = {}) =>
      fields
        .args(input.fields)
        .andThen((checked) =>
          tenant().andThen((organizationId) =>
            call(
              "report_sick",
              {
                tenant: organizationId,
                user_id: input.userId ?? null,
                started_on: input.startedOn?.toString() ?? null,
                expected_return_on: input.expectedReturnOn?.toString() ?? null,
                absence_bps: input.absenceBps ?? 10_000,
                note: input.note ?? null,
                ...(checked === undefined ? {} : { fields: checked }),
              },
              sickCase("report_sick"),
            ).andThen(fields.row),
          ),
        ),
    update: (input) =>
      call(
        "update_sick_leave",
        {
          case_id: input.caseId,
          absence_bps: input.absenceBps ?? null,
          expected_return_on: input.expectedReturnOn?.toString() ?? null,
          note: input.note ?? null,
          on_date: input.on?.toString() ?? null,
        },
        sickCase("update_sick_leave"),
      ).andThen(fields.row),
    recover: (input) =>
      call(
        "recover_sick_leave",
        {
          case_id: input.caseId,
          returned_on: input.returnedOn?.toString() ?? null,
        },
        sickCase("recover_sick_leave"),
      ).andThen(fields.row),
    get: (caseId) =>
      call(
        "get_sick_leave_case",
        { case_id: caseId },
        sickCase("get_sick_leave_case"),
      ).andThen(fields.row),
    list: (list = {}) =>
      tenant().andThen((organizationId) =>
        call(
          "list_sick_leave",
          {
            tenant: organizationId,
            status: list.status ?? null,
            user_id: list.userId ?? null,
          },
          (value) =>
            recordsOf(value, "list_sick_leave").map(
              sickCase("list_sick_leave"),
            ),
        ).andThen(fields.rows),
      ),
    days: ({ caseId, country, region }) =>
      call(
        "sick_leave_days",
        { case_id: caseId, country: country ?? null, region: region ?? null },
        (value) => {
          const row = recordOf(value, "sick_leave_days");

          return {
            caseId: textOf(row["caseId"]),
            calendarDays: Number(row["calendarDays"]),
            workingDays: Number(row["workingDays"]),
            publicHolidays: Number(row["publicHolidays"]),
          };
        },
      ),
  };

  return withBlockHooks(client, options.hooks, {
    block: "sick-leave",
    ...(options.logger ? { logger: options.logger } : {}),
  });
}
