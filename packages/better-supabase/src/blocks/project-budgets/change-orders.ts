import type { Money } from "../../commerce/money.ts";
import type { BlockCall } from "../../core/block-helpers.ts";
import type { AsyncResult } from "../../core/result.ts";
import type {
  BillingMethodKind,
  SubscriptionInterval,
} from "./billing-methods.ts";
import type { ProjectProfitability } from "./project-budgets.ts";

import { temporal } from "../../core/temporal-required.ts";
import { amountText } from "../money-codec.ts";
import {
  optionalInstant,
  optionalText,
  recordOf,
  recordsOf,
  requiredInstant,
  textOf,
} from "../shared.ts";

/** Where a change order is. Only `approved` moves the budget. */
export type ChangeOrderStatus =
  | "draft"
  | "submitted"
  | "approved"
  | "rejected"
  | "withdrawn";

/** Extra work or reduced work on a project's budget (meer- en minderwerk). */
export interface ChangeOrder {
  readonly id: string;
  readonly organizationId: string;
  readonly budgetId: string;
  /** Counts from 1 per budget. */
  readonly number: number;
  readonly title: string;
  readonly kind: "addition" | "reduction";
  readonly hours: number;
  readonly amount: bigint;
  readonly reason?: string;
  readonly status: ChangeOrderStatus;
  readonly submittedAt?: Temporal.Instant;
  readonly decidedBy?: string;
  readonly decidedAt?: Temporal.Instant;
  readonly decisionNote?: string;
  readonly createdBy?: string;
  readonly createdAt: Temporal.Instant;
}

export interface ChangeOrderInput {
  readonly projectId: string;
  readonly title: string;
  readonly kind: "addition" | "reduction";
  /** Hours added or removed, zero or more. */
  readonly hours?: number;
  /** Money added or removed in the budget's currency, zero or more. */
  readonly amount?: Money;
  readonly reason?: string;
}

/** One phase fee of a project billed per phase. */
export interface ProjectPhaseFee {
  readonly id: string;
  readonly label: string;
  readonly amount: bigint;
  readonly completedAt?: Temporal.Instant;
  readonly billedAt?: Temporal.Instant;
}

/** How a project is billed. */
export interface ProjectBillingMethod {
  readonly budgetId: string;
  readonly projectId: string;
  readonly organizationId: string;
  readonly method: BillingMethodKind;
  /** The prepaid hours card, under `hours_card`. */
  readonly hoursCardId?: string;
  /** The fee per period, under `subscription`. */
  readonly fee?: bigint;
  readonly interval?: SubscriptionInterval;
  readonly startsOn?: Temporal.PlainDate;
  readonly endsOn?: Temporal.PlainDate;
  readonly phases: readonly ProjectPhaseFee[];
  readonly updatedAt: Temporal.Instant;
}

export interface ProjectBillingMethodInput {
  readonly projectId: string;
  readonly method: BillingMethodKind;
  readonly hoursCardId?: string;
  readonly fee?: bigint;
  readonly interval?: SubscriptionInterval;
  readonly startsOn?: Temporal.PlainDate;
  readonly endsOn?: Temporal.PlainDate;
  /** Replaces the phase fees when given. */
  readonly phases?: readonly {
    readonly label: string;
    readonly amount: bigint;
  }[];
}

/** The billing method and change order methods of the project budgets client. */
export interface ProjectBudgetsChanges {
  /**
   * Sets how a project is billed, linked to its budget. Needs
   * `project_budgets.manage`.
   */
  setBillingMethod(
    input: ProjectBillingMethodInput,
  ): AsyncResult<ProjectBillingMethod>;
  /** The billing method, or `null` when none is set. */
  billingMethod(projectId: string): AsyncResult<ProjectBillingMethod | null>;
  /** Marks a phase complete or billed. */
  updatePhase(input: {
    readonly phaseId: string;
    readonly complete?: boolean;
    readonly billed?: boolean;
  }): AsyncResult<ProjectPhaseFee>;
  /** Starts a draft change order. Needs `project_budgets.manage`. */
  createChangeOrder(input: ChangeOrderInput): AsyncResult<ChangeOrder>;
  /**
   * Submits, withdraws, approves or rejects a change order. A decided one is
   * final; a wrong move fails with `BUDGET_CHANGE_ORDER_STATE`.
   */
  decideChangeOrder(input: {
    readonly changeOrderId: string;
    readonly action: "submit" | "withdraw" | "approve" | "reject";
    readonly note?: string;
  }): AsyncResult<ChangeOrder>;
  /** The change orders of a project, oldest first. */
  changeOrders(input: {
    readonly projectId: string;
    readonly status?: ChangeOrderStatus;
  }): AsyncResult<readonly ChangeOrder[]>;
}

function count(value: unknown, field: string): number {
  const found = Number(value);

  if (!Number.isFinite(found)) {
    throw new TypeError(`${field} is not a number`);
  }

  return found;
}

function bigint(value: unknown, field: string): bigint {
  try {
    return BigInt(textOf(value));
  } catch {
    throw new TypeError(`${field} is not an integer`);
  }
}

function changeOf(value: unknown, fn: string): ChangeOrder {
  const row = recordOf(value, fn);
  const reason = optionalText(row["reason"]);
  const submittedAt = optionalInstant(row["submittedAt"]);
  const decidedBy = optionalText(row["decidedBy"]);
  const decidedAt = optionalInstant(row["decidedAt"]);
  const decisionNote = optionalText(row["decisionNote"]);
  const createdBy = optionalText(row["createdBy"]);

  return {
    id: textOf(row["id"]),
    organizationId: textOf(row["organizationId"]),
    budgetId: textOf(row["budgetId"]),
    number: count(row["number"], "number"),
    title: textOf(row["title"]),
    // SAFETY: the SQL check allows exactly these values.
    kind: textOf(row["kind"]) as ChangeOrder["kind"],
    hours: count(row["hours"], "hours"),
    amount: bigint(row["amount"], "amount"),
    // SAFETY: the SQL check allows exactly these values.
    status: textOf(row["status"]) as ChangeOrderStatus,
    createdAt: requiredInstant(row["createdAt"], "createdAt"),
    ...(reason === undefined ? {} : { reason }),
    ...(submittedAt === undefined ? {} : { submittedAt }),
    ...(decidedBy === undefined ? {} : { decidedBy }),
    ...(decidedAt === undefined ? {} : { decidedAt }),
    ...(decisionNote === undefined ? {} : { decisionNote }),
    ...(createdBy === undefined ? {} : { createdBy }),
  };
}

function phaseOf(value: unknown, fn: string): ProjectPhaseFee {
  const row = recordOf(value, fn);
  const completedAt = optionalInstant(row["completedAt"]);
  const billedAt = optionalInstant(row["billedAt"]);

  return {
    id: textOf(row["id"]),
    label: textOf(row["label"]),
    amount: bigint(row["amount"], "amount"),
    ...(completedAt === undefined ? {} : { completedAt }),
    ...(billedAt === undefined ? {} : { billedAt }),
  };
}

function methodOf(value: unknown, fn: string): ProjectBillingMethod {
  const row = recordOf(value, fn);
  const card = optionalText(row["hoursCardId"]);
  const fee = optionalText(row["fee"]);
  const interval = optionalText(row["interval"]);
  const startsOn = optionalText(row["startsOn"]);
  const endsOn = optionalText(row["endsOn"]);

  return {
    budgetId: textOf(row["budgetId"]),
    projectId: textOf(row["projectId"]),
    organizationId: textOf(row["organizationId"]),
    // SAFETY: the SQL check allows exactly these values.
    method: textOf(row["method"]) as BillingMethodKind,
    phases: recordsOf(row["phases"], fn).map((phase) => phaseOf(phase, fn)),
    updatedAt: requiredInstant(row["updatedAt"], "updatedAt"),
    ...(card === undefined ? {} : { hoursCardId: card }),
    ...(fee === undefined ? {} : { fee: BigInt(fee) }),
    // SAFETY: the SQL check allows exactly these values.
    ...(interval === undefined
      ? {}
      : { interval: interval as SubscriptionInterval }),
    ...(startsOn === undefined
      ? {}
      : { startsOn: temporal().PlainDate.from(startsOn) }),
    ...(endsOn === undefined
      ? {}
      : { endsOn: temporal().PlainDate.from(endsOn) }),
  };
}

/** The billing method and change order methods over a block call. */
export function changeMethods(
  call: BlockCall,
  tenant: () => AsyncResult<string>,
): ProjectBudgetsChanges {
  return {
    setBillingMethod: (input) =>
      tenant().andThen((organizationId) =>
        call(
          "save_project_billing_method",
          {
            tenant: organizationId,
            project_id: input.projectId,
            attrs: {
              method: input.method,
              ...(input.hoursCardId === undefined
                ? {}
                : { hoursCardId: input.hoursCardId }),
              ...(input.fee === undefined ? {} : { fee: input.fee.toString() }),
              ...(input.interval === undefined
                ? {}
                : { interval: input.interval }),
              ...(input.startsOn === undefined
                ? {}
                : { startsOn: input.startsOn.toString() }),
              ...(input.endsOn === undefined
                ? {}
                : { endsOn: input.endsOn.toString() }),
            },
            phases:
              input.phases === undefined
                ? null
                : input.phases.map((phase) => ({
                    label: phase.label,
                    amount: phase.amount.toString(),
                  })),
          },
          (value) => methodOf(value, "save_project_billing_method"),
        ),
      ),
    billingMethod: (projectId) =>
      call("get_project_billing_method", { project_id: projectId }, (value) =>
        value === null ? null : methodOf(value, "get_project_billing_method"),
      ),
    updatePhase: ({ phaseId, complete, billed }) =>
      call(
        "update_project_phase",
        {
          phase_id: phaseId,
          attrs: {
            ...(complete === undefined ? {} : { complete }),
            ...(billed === undefined ? {} : { billed }),
          },
        },
        (value) => phaseOf(value, "update_project_phase"),
      ),
    createChangeOrder: (input) =>
      tenant().andThen((organizationId) =>
        call(
          "create_change_order",
          {
            tenant: organizationId,
            project_id: input.projectId,
            attrs: {
              title: input.title,
              kind: input.kind,
              ...(input.hours === undefined ? {} : { hours: input.hours }),
              ...(input.amount === undefined
                ? {}
                : { amount: amountText(input.amount) }),
              ...(input.reason === undefined ? {} : { reason: input.reason }),
            },
          },
          (value) => changeOf(value, "create_change_order"),
        ),
      ),
    decideChangeOrder: ({ changeOrderId, action, note }) =>
      call(
        "decide_change_order",
        { change_id: changeOrderId, action, note: note ?? null },
        (value) => changeOf(value, "decide_change_order"),
      ),
    changeOrders: ({ projectId, status }) =>
      call(
        "list_change_orders",
        { project_id: projectId, status: status ?? null },
        (value) =>
          recordsOf(value, "list_change_orders").map((row) =>
            changeOf(row, "list_change_orders"),
          ),
      ),
  };
}

/** The budget of a project after its change orders, against what it has used. */
export interface BudgetVsActual {
  readonly currency: string;
  /** The budget as saved. */
  readonly base: { readonly hours: number; readonly amount: bigint };
  /** Approved additions less approved reductions. */
  readonly approved: { readonly hours: number; readonly amount: bigint };
  /** Submitted changes still waiting for a decision, same sign rule. */
  readonly pending: { readonly hours: number; readonly amount: bigint };
  /** `base` plus `approved`. */
  readonly effective: { readonly hours: number; readonly amount: bigint };
  readonly actual: { readonly hours: number; readonly cost: bigint };
  /** Effective budget less actual: negative when over. */
  readonly variance: { readonly hours: number; readonly amount: bigint };
  /** The larger of the hours and cost shares of the effective budget. */
  readonly usedBps: number;
  readonly status: "none" | "ok" | "warn" | "stop";
  /** The budget has no figure to compare against. */
  readonly unbudgeted: boolean;
  readonly lines: readonly {
    readonly label: string;
    readonly hoursBudget: number;
    readonly hours: number;
    readonly hoursVariance: number;
    readonly amountBudget: bigint;
    readonly cost: bigint;
    readonly amountVariance: bigint;
  }[];
}

const signed = (order: ChangeOrder, value: bigint): bigint =>
  order.kind === "addition" ? value : -value;

/**
 * The budget with its approved change orders against the hours and cost used.
 * It is a pure view over `profitability` and `changeOrders`: only approved
 * orders move the budget, submitted ones show as `pending`, and the warn and
 * stop shares apply to the effective budget.
 */
export function budgetVsActual(input: {
  readonly profitability: ProjectProfitability;
  readonly changeOrders: readonly ChangeOrder[];
}): BudgetVsActual {
  const { profitability: figures } = input;
  const budget = figures.budget;
  const currency = budget?.currency ?? "";

  const sum = (
    status: ChangeOrderStatus,
  ): { readonly hours: number; readonly amount: bigint } => {
    let hours = 0;
    let amount = 0n;

    for (const order of input.changeOrders) {
      if (order.status === status) {
        hours += order.kind === "addition" ? order.hours : -order.hours;
        amount += signed(order, order.amount);
      }
    }

    return { hours, amount };
  };

  const base = {
    hours: budget?.hours ?? 0,
    amount: budget?.amount?.amount ?? 0n,
  };

  const approved = sum("approved");
  const pending = sum("submitted");

  const effective = {
    hours: Math.max(base.hours + approved.hours, 0),
    amount:
      base.amount + approved.amount > 0n ? base.amount + approved.amount : 0n,
  };

  const cost = figures.costUsed?.amount ?? 0n;

  const hoursBps =
    effective.hours > 0
      ? Math.round((figures.hours * 10_000) / effective.hours)
      : 0;

  const amountBps =
    effective.amount > 0n ? Number((cost * 10_000n) / effective.amount) : 0;

  const usedBps = Math.max(hoursBps, amountBps);
  let status: BudgetVsActual["status"] = "none";

  if (budget !== undefined) {
    status = "ok";

    if (usedBps >= budget.stopBps) {
      status = "stop";
    } else if (usedBps >= budget.warnBps) {
      status = "warn";
    }
  }

  return {
    currency,
    base,
    approved,
    pending,
    effective,
    actual: { hours: figures.hours, cost },
    variance: {
      hours: effective.hours - figures.hours,
      amount: effective.amount - cost,
    },
    usedBps,
    status,
    unbudgeted:
      budget === undefined ||
      (effective.hours === 0 && effective.amount === 0n),
    lines: figures.lines.map((line) => {
      const amountBudget = line.amountBudget?.amount ?? 0n;
      const hoursBudget = line.hoursBudget ?? 0;

      return {
        label: line.label,
        hoursBudget,
        hours: line.hours,
        hoursVariance: hoursBudget - line.hours,
        amountBudget,
        cost: line.cost.amount,
        amountVariance: amountBudget - line.cost.amount,
      };
    }),
  };
}
