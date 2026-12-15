import type { AsyncResult } from "../../core/result.ts";
import type { BlockCall } from "../shared.ts";

import { optionalText, recordOf, recordsOf, textOf } from "../shared.ts";

/** One version of a commission plan: the terms as they were from `version` on. */
export interface CommissionPlanVersion {
  readonly planId: string;
  readonly version: number;
  readonly name: string;
  readonly kind: string;
  readonly rateBps?: number;
  /** The days after a sale in which a cancellation takes the commission back. */
  readonly clawbackDays?: number;
  readonly createdAt: string;
}

/** A plan that says when an earned commission can be paid out. */
export interface CommissionPayoutPlan {
  readonly id: string;
  readonly name: string;
  /** Days after the sale that a commission is held before it can be paid. */
  readonly holdDays: number;
  readonly archivedAt?: string;
}

/** A payout plan given to a seller for a range of dates. */
export interface CommissionPayoutAssignment {
  readonly id: string;
  readonly planId: string;
  readonly sellerId: string;
  readonly startsOn: string;
  readonly endsOn?: string;
}

/**
 * `reversed` before payout, `netted` when it comes off the next statement, then
 * `applied`.
 */
export type CommissionClawbackStatus = "reversed" | "netted" | "applied";

/** A commission taken back after the sale was cancelled. */
export interface CommissionClawback {
  readonly id: string;
  readonly commissionId: string;
  readonly sellerId: string;
  /** In minor units, as text. */
  readonly amount: string;
  readonly currency: string;
  readonly cancelledOn: string;
  readonly reason?: string;
  readonly status: CommissionClawbackStatus;
  readonly statementId?: string;
}

/** Clawbacks, versioned plans and payout plans of the `commissions` block. */
export interface CommissionTerms {
  /**
   * Sets the clawback term of a plan, or `null` for none. It is a new plan
   * version; commissions already accrued keep the version that priced them.
   */
  setClawbackDays(input: {
    readonly planId: string;
    readonly days: number | null;
  }): AsyncResult<{ readonly version: number; readonly clawbackDays?: number }>;
  planVersions(planId: string): AsyncResult<readonly CommissionPlanVersion[]>;
  /** Creates a payout plan, or changes the one named by `planId`. */
  savePayoutPlan(input: {
    readonly name: string;
    readonly holdDays: number;
    readonly planId?: string;
    readonly archived?: boolean;
  }): AsyncResult<CommissionPayoutPlan>;
  assignPayoutPlan(input: {
    readonly planId: string;
    readonly sellerId: string;
    readonly startsOn?: string;
    readonly endsOn?: string;
  }): AsyncResult<CommissionPayoutAssignment>;
  /**
   * Takes back the commissions earned on a cancelled record when the
   * cancellation falls inside the clawback term of their plan. A commission on
   * a finalized or paid statement comes off the seller's next statement.
   * Calling it again changes nothing.
   */
  clawback(input: {
    readonly source: { readonly type: string; readonly id: string };
    readonly cancelledOn?: string;
    readonly reason?: string;
  }): AsyncResult<readonly CommissionClawback[]>;
  listClawbacks(input?: {
    readonly sellerId?: string;
  }): AsyncResult<readonly CommissionClawback[]>;
}

function defined(values: Record<string, unknown>): Record<string, unknown> {
  return Object.fromEntries(
    Object.entries(values).filter(([, each]) => each !== undefined),
  );
}

function clawbackOf(value: unknown): CommissionClawback {
  const row = recordOf(value, "commission clawback");
  const reason = optionalText(row["reason"]);
  const statementId = optionalText(row["statementId"]);
  const status = textOf(row["status"]);

  if (status !== "reversed" && status !== "netted" && status !== "applied") {
    throw new TypeError(`Unknown clawback status ${status}`);
  }

  return {
    id: textOf(row["id"]),
    commissionId: textOf(row["commissionId"]),
    sellerId: textOf(row["sellerId"]),
    amount: textOf(row["amount"]),
    currency: textOf(row["currency"]),
    cancelledOn: textOf(row["cancelledOn"]),
    status,
    ...(reason === undefined ? {} : { reason }),
    ...(statementId === undefined ? {} : { statementId }),
  };
}

/** The terms methods of the commissions client. */
export function commissionTerms(
  call: BlockCall,
  tenant: () => AsyncResult<string>,
): CommissionTerms {
  return {
    setClawbackDays: ({ planId, days }) =>
      call(
        "set_commission_plan_clawback",
        { plan_id: planId, clawback_days: days },
        (value) => {
          const row = recordOf(value, "set_commission_plan_clawback");

          return {
            version: Number(row["version"]),
            ...(row["clawbackDays"] === null ||
            row["clawbackDays"] === undefined
              ? {}
              : { clawbackDays: Number(row["clawbackDays"]) }),
          };
        },
      ),
    planVersions: (planId) =>
      call("list_commission_plan_versions", { plan_id: planId }, (value) =>
        recordsOf(value, "list_commission_plan_versions").map((row) => {
          const rateBps = row["rateBps"];
          const clawbackDays = row["clawbackDays"];

          return {
            planId,
            version: Number(row["version"]),
            name: textOf(row["name"]),
            kind: textOf(row["kind"]),
            createdAt: textOf(row["createdAt"]),
            ...(rateBps === null || rateBps === undefined
              ? {}
              : { rateBps: Number(rateBps) }),
            ...(clawbackDays === null || clawbackDays === undefined
              ? {}
              : { clawbackDays: Number(clawbackDays) }),
          };
        }),
      ),
    savePayoutPlan: (input) =>
      tenant().andThen((organizationId) =>
        call(
          "upsert_commission_payout_plan",
          {
            tenant: organizationId,
            name: input.name,
            hold_days: input.holdDays,
            ...defined({ plan_id: input.planId, archived: input.archived }),
          },
          (value) => {
            const row = recordOf(value, "upsert_commission_payout_plan");
            const archivedAt = optionalText(row["archivedAt"]);

            return {
              id: textOf(row["id"]),
              name: textOf(row["name"]),
              holdDays: Number(row["holdDays"]),
              ...(archivedAt === undefined ? {} : { archivedAt }),
            };
          },
        ),
      ),
    assignPayoutPlan: (input) =>
      tenant().andThen((organizationId) =>
        call(
          "assign_commission_payout_plan",
          {
            tenant: organizationId,
            plan_id: input.planId,
            seller_id: input.sellerId,
            ...defined({ starts_on: input.startsOn, ends_on: input.endsOn }),
          },
          (value) => {
            const row = recordOf(value, "assign_commission_payout_plan");
            const endsOn = optionalText(row["endsOn"]);

            return {
              id: textOf(row["id"]),
              planId: textOf(row["planId"]),
              sellerId: textOf(row["sellerId"]),
              startsOn: textOf(row["startsOn"]),
              ...(endsOn === undefined ? {} : { endsOn }),
            };
          },
        ),
      ),
    clawback: (input) =>
      tenant().andThen((organizationId) =>
        call(
          "clawback_commissions",
          {
            tenant: organizationId,
            source_type: input.source.type,
            source_id: input.source.id,
            ...defined({
              cancelled_on: input.cancelledOn,
              reason: input.reason,
            }),
          },
          (value) => recordsOf(value, "clawback_commissions").map(clawbackOf),
        ),
      ),
    listClawbacks: (input = {}) =>
      tenant().andThen((organizationId) =>
        call(
          "list_commission_clawbacks",
          { tenant: organizationId, ...defined({ seller_id: input.sellerId }) },
          (value) =>
            recordsOf(value, "list_commission_clawbacks").map(clawbackOf),
        ),
      ),
  };
}
