import type { Money } from "../../commerce/money.ts";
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
import type { StandardSchemaV1 } from "../../core/standard.ts";
import type { BlockTemporalOptions } from "../shared.ts";
import type { ProjectBudgetsChanges } from "./change-orders.ts";

import { blockFields } from "../../core/block-fields.ts";
import { plainDateOf } from "../../core/block-helpers.ts";
import { withBlockHooks } from "../../core/block-hooks.ts";
import { requireTenant } from "../../core/block-tenant.ts";
import { dbError } from "../../core/errors.ts";
import { isRecord } from "../../core/guards.ts";
import { AsyncResult } from "../../core/result.ts";
import { amountText, moneyOf } from "../money-codec.ts";
import {
  applyTemporal,
  blockCall,
  recordOf,
  recordsOf,
  requiredInstant,
  textOf,
} from "../shared.ts";
import { changeMethods } from "./change-orders.ts";

/** What reaching the stop share does: nothing, a warning, or a refusal. */
export type ProjectBudgetMode = "ignore" | "warn" | "stop";

/** Where a project stands against its budget. `none`: it has no budget. */
export type ProjectBudgetStatus = "none" | "ok" | "warn" | "stop";

export interface ProjectBudgetsOptions<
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
   * A Standard Schema for the budget's extra columns (columns the app's schema
   * files add to the table), keyed by database name.
   */
  readonly fields?: S;
  /** `withBlockHooks` hooks around the client's methods. */
  readonly hooks?: NoInfer<BlockHooks<ProjectBudgets<FieldsOf<S>>>>;
  /** Receives the errors `after` hooks throw. Default: `console`. */
  readonly logger?: Logger;
  readonly mappers?: readonly ErrorMapper[];
}

/** One line of a budget: a work item or a person. */
export interface ProjectBudgetLineInput {
  /** `task`: a work item of the project; `role`: one person's time. */
  readonly kind: "task" | "role";
  readonly label: string;
  /** The work item, for a `task` line. */
  readonly taskId?: string;
  /** The person, for a `role` line. */
  readonly userId?: string;
  readonly hours?: number;
  /** In the budget's currency. */
  readonly amount?: Money;
}

/** What `upsert` takes. It replaces the project's budget. */
export interface ProjectBudgetInput<F extends object = Record<never, never>> {
  readonly projectId: string;
  readonly name?: string;
  /** Needed when `amount` is not given. */
  readonly currency?: string;
  readonly hours?: number;
  /** The money budget, in the cost currency of the rate card. */
  readonly amount?: Money;
  /** The share that warns, in basis points: 8000 is 80%. Default 8000. */
  readonly warnBps?: number;
  /** The share that stops, in basis points. Default 10000. */
  readonly stopBps?: number;
  /** Default `warn`. */
  readonly mode?: ProjectBudgetMode;
  /** When given, replaces the lines the budget had. */
  readonly lines?: readonly ProjectBudgetLineInput[];
  readonly fields?: ExtraFields<F>;
}

export interface ProjectBudgetLine {
  readonly id: string;
  readonly kind: "task" | "role";
  readonly label: string;
  readonly taskId?: string;
  readonly userId?: string;
  readonly hours?: number;
  readonly amount?: Money;
}

/** A project's budget. `F` types the extra columns. */
export interface ProjectBudget<F extends object = Record<never, never>> {
  readonly id: string;
  readonly organizationId: string;
  readonly projectId: string;
  readonly name: string;
  readonly currency: string;
  readonly hours?: number;
  readonly amount?: Money;
  readonly warnBps: number;
  readonly stopBps: number;
  readonly mode: ProjectBudgetMode;
  readonly lines: readonly ProjectBudgetLine[];
  readonly fields: F;
  readonly createdBy?: string;
  readonly createdAt: Temporal.Instant;
  readonly updatedAt: Temporal.Instant;
}

/** The time of a project in one currency. */
export interface ProjectProfitabilityTotals {
  readonly currency: string;
  /** The finished time at the rate card's cost. */
  readonly cost: Money;
  /** The time billed on invoices, at the billed rate. */
  readonly billed: Money;
  /** The billable time no invoice has billed, at its rate. */
  readonly unbilled: Money;
  /** Billed less cost. */
  readonly margin: Money;
  /** Billed and unbilled less cost. */
  readonly forecastMargin: Money;
}

/** A budget line next to what it has used. */
export interface ProjectProfitabilityLine {
  readonly id: string;
  readonly kind: "task" | "role";
  readonly label: string;
  readonly taskId?: string;
  readonly userId?: string;
  readonly hoursBudget?: number;
  readonly amountBudget?: Money;
  readonly hours: number;
  /** Cost in the budget's currency. */
  readonly cost: Money;
}

/** What a project has used against its budget. */
export interface ProjectProfitability {
  readonly projectId: string;
  readonly organizationId: string;
  readonly hours: number;
  /** Hours on time the rate card has no cost for. */
  readonly uncostedHours: number;
  /** Billable unbilled hours the rate card has no rate for. */
  readonly unratedHours: number;
  /** Hours costed in a currency other than the budget's. */
  readonly otherCurrencyHours: number;
  readonly totals: readonly ProjectProfitabilityTotals[];
  /** Absent when the project has no budget. */
  readonly budget?: {
    readonly id: string;
    readonly name: string;
    readonly currency: string;
    readonly hours?: number;
    readonly amount?: Money;
    readonly warnBps: number;
    readonly stopBps: number;
    readonly mode: ProjectBudgetMode;
  };
  /** The hours used, in basis points of the hours budget. */
  readonly hoursUsedBps?: number;
  /** The cost used, in basis points of the money budget. */
  readonly amountUsedBps?: number;
  /** The cost in the budget's currency. */
  readonly costUsed?: Money;
  readonly status: ProjectBudgetStatus;
  readonly lines: readonly ProjectProfitabilityLine[];
}

/**
 * The figures with the work to come added; `check` throws a conflict past a
 * stop.
 */
export type ProjectBudgetCheck = ProjectProfitability;

/** One age band of unbilled time. */
export interface ProjectUnbilledBucket {
  /** `0-30`, `31-60`, `61-90` or `90+` days. */
  readonly bucket: "0-30" | "31-60" | "61-90" | "90+";
  readonly hours: number;
  readonly totals: readonly {
    readonly currency: string;
    readonly amount: Money;
  }[];
}

export interface ProjectUnbilledAgeing {
  readonly projectId: string;
  readonly asOf: Temporal.PlainDate;
  readonly unratedHours: number;
  readonly buckets: readonly ProjectUnbilledBucket[];
}

/** What billing the project now would charge. */
export interface ProjectBillingPreview {
  readonly projectId: string;
  readonly hours: number;
  readonly unratedHours: number;
  readonly lines: readonly {
    readonly userId?: string;
    readonly hours: number;
    readonly rate?: Money;
    readonly currency?: string;
    readonly amount?: Money;
  }[];
  readonly totals: readonly {
    readonly currency: string;
    readonly amount: Money;
  }[];
}

/** The `project-budgets` SQL module as typed calls. `F` types the extra columns. */
export interface ProjectBudgets<
  F extends object = Record<never, never>,
> extends ProjectBudgetsChanges {
  /**
   * Saves a project's budget, replacing the one it had. Needs
   * `project_budgets.manage`.
   */
  upsert(input: ProjectBudgetInput<F>): AsyncResult<ProjectBudget<F>>;
  /** Needs `project_budgets.read`. */
  get(projectId: string): AsyncResult<ProjectBudget<F>>;
  /** The organization's budgets, newest first. */
  list(): AsyncResult<readonly ProjectBudget<F>[]>;
  /** Removes a project's budget and its lines. */
  delete(projectId: string): AsyncResult<ProjectBudget<F>>;
  /** Hours and cost against the budget per line, and the margin per currency. */
  profitability(projectId: string): AsyncResult<ProjectProfitability>;
  /**
   * The figures with work still to log added. A budget in `stop` mode that the
   * work would take to its stop share fails with a conflict
   * (`PROJECT_BUDGET_STOPPED`).
   */
  check(input: {
    readonly projectId: string;
    readonly extraHours?: number;
    /** In the budget's currency. */
    readonly extraCost?: Money;
  }): AsyncResult<ProjectBudgetCheck>;
  /** Unbilled billable time by age. */
  unbilledAgeing(input: {
    readonly projectId: string;
    /** Default today. */
    readonly asOf?: Temporal.PlainDate;
  }): AsyncResult<ProjectUnbilledAgeing>;
  /** The unbilled billable time per person and rate. Saves nothing. */
  billingPreview(projectId: string): AsyncResult<ProjectBillingPreview>;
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

function optionalNumber(value: unknown): number | undefined {
  if (value === null || value === undefined || value === "") {
    return undefined;
  }

  const found = Number(value);

  return Number.isFinite(found) ? found : undefined;
}

function numberOf(value: unknown, field: string): number {
  const found = optionalNumber(value);

  if (found === undefined) {
    throw new TypeError(`${field} is not a number`);
  }

  return found;
}

function optionalText(value: unknown): string | undefined {
  return typeof value === "string" ? value : undefined;
}

function optionalMoney(
  value: unknown,
  currency: unknown,
  field: string,
): Money | undefined {
  return value === null || value === undefined
    ? undefined
    : moneyOf(value, currency, field);
}

function modeOf(value: unknown): ProjectBudgetMode {
  // SAFETY: the SQL check constraint limits mode to these values.
  return textOf(value) as ProjectBudgetMode;
}

function kindOf(value: unknown): "task" | "role" {
  // SAFETY: the SQL check constraint limits kind to these values.
  return textOf(value) as "task" | "role";
}

function budgetOf(value: unknown, fn: string): ProjectBudget {
  const row = recordOf(value, fn);
  const currency = row["currency"];

  return {
    id: textOf(row["id"]),
    organizationId: textOf(row["organizationId"]),
    projectId: textOf(row["projectId"]),
    name: textOf(row["name"]),
    currency: textOf(currency),
    warnBps: numberOf(row["warnBps"], "warnBps"),
    stopBps: numberOf(row["stopBps"], "stopBps"),
    mode: modeOf(row["mode"]),
    lines: recordsOf(row["lines"], fn).map((line) => ({
      id: textOf(line["id"]),
      kind: kindOf(line["kind"]),
      label: textOf(line["label"]),
      ...optional("taskId", optionalText(line["taskId"])),
      ...optional("userId", optionalText(line["userId"])),
      ...optional("hours", optionalNumber(line["hours"])),
      ...optional("amount", optionalMoney(line["amount"], currency, "amount")),
    })),
    fields: isRecord(row["fields"]) ? row["fields"] : {},
    createdAt: requiredInstant(row["createdAt"], "createdAt"),
    updatedAt: requiredInstant(row["updatedAt"], "updatedAt"),
    ...optional("hours", optionalNumber(row["hoursBudget"])),
    ...optional(
      "amount",
      optionalMoney(row["amountBudget"], currency, "amountBudget"),
    ),
    ...optional("createdBy", optionalText(row["createdBy"])),
  };
}

function totalsOf(value: unknown, fn: string): ProjectProfitabilityTotals[] {
  return recordsOf(value, fn).map((row) => {
    const currency = row["currency"];

    const amount = (field: string): Money =>
      moneyOf(row[field], currency, field);

    return {
      currency: textOf(currency),
      cost: amount("cost"),
      billed: amount("billed"),
      unbilled: amount("unbilled"),
      margin: amount("margin"),
      forecastMargin: amount("forecastMargin"),
    };
  });
}

function currencyTotals(
  value: unknown,
  fn: string,
): readonly { readonly currency: string; readonly amount: Money }[] {
  return recordsOf(value, fn).map((row) => ({
    currency: textOf(row["currency"]),
    amount: moneyOf(row["amount"], row["currency"], "amount"),
  }));
}

function profitabilityOf(value: unknown, fn: string): ProjectProfitability {
  const row = recordOf(value, fn);
  const budget = isRecord(row["budget"]) ? row["budget"] : undefined;
  const currency = budget?.["currency"];
  const used = optionalNumber(row["hoursUsedBps"]);
  const amountUsed = optionalNumber(row["amountUsedBps"]);

  return {
    projectId: textOf(row["projectId"]),
    organizationId: textOf(row["organizationId"]),
    hours: numberOf(row["hours"], "hours"),
    uncostedHours: numberOf(row["uncostedHours"], "uncostedHours"),
    unratedHours: numberOf(row["unratedHours"], "unratedHours"),
    otherCurrencyHours: numberOf(
      row["otherCurrencyHours"],
      "otherCurrencyHours",
    ),
    totals: totalsOf(row["totals"], fn),
    // SAFETY: the SQL function returns one of these statuses.
    status: textOf(row["status"]) as ProjectBudgetStatus,
    lines: recordsOf(row["lines"], fn).map((line) => ({
      id: textOf(line["id"]),
      kind: kindOf(line["kind"]),
      label: textOf(line["label"]),
      hours: numberOf(line["hours"], "hours"),
      cost: moneyOf(line["cost"], currency, "cost"),
      ...optional("taskId", optionalText(line["taskId"])),
      ...optional("userId", optionalText(line["userId"])),
      ...optional("hoursBudget", optionalNumber(line["hoursBudget"])),
      ...optional(
        "amountBudget",
        optionalMoney(line["amountBudget"], currency, "amountBudget"),
      ),
    })),
    ...(budget === undefined
      ? {}
      : {
          budget: {
            id: textOf(budget["id"]),
            name: textOf(budget["name"]),
            currency: textOf(currency),
            warnBps: numberOf(budget["warnBps"], "warnBps"),
            stopBps: numberOf(budget["stopBps"], "stopBps"),
            mode: modeOf(budget["mode"]),
            ...optional("hours", optionalNumber(budget["hoursBudget"])),
            ...optional(
              "amount",
              optionalMoney(budget["amountBudget"], currency, "amountBudget"),
            ),
          },
        }),
    ...optional("hoursUsedBps", used),
    ...optional("amountUsedBps", amountUsed),
    ...optional(
      "costUsed",
      optionalMoney(row["costUsed"], currency, "costUsed"),
    ),
  };
}

function budgetCurrency(input: {
  readonly currency?: string;
  readonly amount?: Money;
  readonly lines?: readonly ProjectBudgetLineInput[];
}): string | AsyncResult<never> {
  const currency = input.amount?.currency ?? input.currency;

  const mixed =
    input.amount !== undefined &&
    input.currency !== undefined &&
    input.amount.currency !== input.currency;

  const lineMixed = (input.lines ?? []).some(
    (line) => line.amount !== undefined && line.amount.currency !== currency,
  );

  return currency === undefined || mixed || lineMixed
    ? AsyncResult.err(
        dbError(
          "invalid_input",
          "give a currency, and keep every amount in it",
          { hint: "PROJECT_BUDGET_INVALID" },
        ),
      )
    : currency;
}

function lineArg(line: ProjectBudgetLineInput): Record<string, unknown> {
  return {
    kind: line.kind,
    label: line.label,
    ...optional("taskId", line.taskId),
    ...optional("userId", line.userId),
    ...optional("hours", line.hours),
    ...optional(
      "amount",
      line.amount === undefined ? undefined : amountText(line.amount),
    ),
  };
}

/** The `project-budgets` SQL module as typed calls. */
export function createProjectBudgets<
  S extends StandardSchemaV1 | undefined = undefined,
>(options: ProjectBudgetsOptions<S>): ProjectBudgets<FieldsOf<S>> {
  type F = FieldsOf<S>;

  applyTemporal(options);
  const call = blockCall(options.transport, options.schema, options.mappers);
  const tenant = (): AsyncResult<string> => requireTenant(options.tenant);

  const budget =
    (fn: string) =>
    (value: unknown): ProjectBudget =>
      budgetOf(value, fn);

  const fields: BlockFields<F> = blockFields(
    options.fields,
    "project budget fields",
  );

  const client: ProjectBudgets<F> = {
    ...changeMethods(call, tenant),
    upsert: (input) => {
      const currency = budgetCurrency(input);

      if (typeof currency !== "string") {
        return currency;
      }

      return fields
        .args(input.fields)
        .andThen((checked) =>
          tenant().andThen((organizationId) =>
            call(
              "save_project_budget",
              {
                tenant: organizationId,
                project_id: input.projectId,
                budget: {
                  currency,
                  ...optional("name", input.name),
                  ...optional("hoursBudget", input.hours),
                  ...optional(
                    "amountBudget",
                    input.amount === undefined
                      ? undefined
                      : amountText(input.amount),
                  ),
                  ...optional("warnBps", input.warnBps),
                  ...optional("stopBps", input.stopBps),
                  ...optional("mode", input.mode),
                },
                lines:
                  input.lines === undefined ? null : input.lines.map(lineArg),
                ...(checked === undefined ? {} : { fields: checked }),
              },
              budget("save_project_budget"),
            ).andThen(fields.row),
          ),
        );
    },
    get: (projectId) =>
      call(
        "get_project_budget",
        { project_id: projectId },
        budget("get_project_budget"),
      ).andThen(fields.row),
    list: () =>
      tenant().andThen((organizationId) =>
        call("list_project_budgets", { tenant: organizationId }, (value) =>
          recordsOf(value, "list_project_budgets").map(
            budget("list_project_budgets"),
          ),
        ).andThen(fields.rows),
      ),
    delete: (projectId) =>
      call(
        "delete_project_budget",
        { project_id: projectId },
        budget("delete_project_budget"),
      ).andThen(fields.row),
    profitability: (projectId) =>
      call("project_profitability", { project_id: projectId }, (value) =>
        profitabilityOf(value, "project_profitability"),
      ),
    check: ({ projectId, extraHours, extraCost }) =>
      call(
        "check_project_budget",
        {
          project_id: projectId,
          extra_hours: extraHours ?? 0,
          extra_amount: extraCost === undefined ? 0 : amountText(extraCost),
        },
        (value) => profitabilityOf(value, "check_project_budget"),
      ),
    unbilledAgeing: ({ projectId, asOf }) =>
      call(
        "project_unbilled_ageing",
        { project_id: projectId, as_of: asOf?.toString() ?? null },
        (value) => {
          const row = recordOf(value, "project_unbilled_ageing");

          return {
            projectId: textOf(row["projectId"]),
            asOf: plainDateOf(row["asOf"]),
            unratedHours: numberOf(row["unratedHours"], "unratedHours"),
            buckets: recordsOf(row["buckets"], "project_unbilled_ageing").map(
              (bucket) => ({
                // SAFETY: the SQL function returns one of the four bands.
                bucket: textOf(
                  bucket["bucket"],
                ) as ProjectUnbilledBucket["bucket"],
                hours: numberOf(bucket["hours"], "hours"),
                totals: currencyTotals(
                  bucket["totals"],
                  "project_unbilled_ageing",
                ),
              }),
            ),
          };
        },
      ),
    billingPreview: (projectId) =>
      call("project_billing_preview", { project_id: projectId }, (value) => {
        const row = recordOf(value, "project_billing_preview");

        return {
          projectId: textOf(row["projectId"]),
          hours: numberOf(row["hours"], "hours"),
          unratedHours: numberOf(row["unratedHours"], "unratedHours"),
          lines: recordsOf(row["lines"], "project_billing_preview").map(
            (line) => ({
              hours: numberOf(line["hours"], "hours"),
              ...optional("userId", optionalText(line["userId"])),
              ...optional(
                "rate",
                optionalMoney(line["rate"], line["currency"], "rate"),
              ),
              ...optional("currency", optionalText(line["currency"])),
              ...optional(
                "amount",
                optionalMoney(line["amount"], line["currency"], "amount"),
              ),
            }),
          ),
          totals: currencyTotals(row["totals"], "project_billing_preview"),
        };
      }),
  };

  return withBlockHooks(client, options.hooks, {
    block: "project-budgets",
    ...(options.logger ? { logger: options.logger } : {}),
  });
}
