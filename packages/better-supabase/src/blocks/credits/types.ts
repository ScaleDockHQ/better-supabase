import type { FieldsOf } from "../../core/block-fields.ts";
import type { BlockHooks } from "../../core/block-hooks.ts";
import type { IdempotencyClaims } from "../../core/idempotent-write.ts";
import type { Logger } from "../../core/logger.ts";
import type { AsyncResult } from "../../core/result.ts";
import type { StandardSchemaV1 } from "../../core/standard.ts";
import type { RecordRef } from "../../schema/types.ts";
import type { BlockOptions } from "../shared.ts";
import type { CreditGrantKind } from "./events.ts";

export type { CreditGrantKind } from "./events.ts";

/** Where a grant stands: spendable, used up, past its date or taken back. */
export type CreditGrantStatus = "active" | "exhausted" | "expired" | "revoked";

/**
 * What a transaction did: `grant` adds credits, `consume` pays for usage,
 * `adjust` is a manual debit, `expire` and `revoke` remove what a grant had
 * left.
 */
export type CreditTransactionKind =
  | "grant"
  | "consume"
  | "adjust"
  | "expire"
  | "revoke";

/** How often a plan's allowance resets; `billing` follows the subscription. */
export type CreditAllowancePeriod =
  | "day"
  | "week"
  | "month"
  | "year"
  | "billing";

/** One planned action: `quantity` units (default 1) on a usage meter. */
export interface CreditAction {
  readonly meter: string;
  readonly quantity?: number;
}

/** Credits a tenant holds from one source. */
export interface CreditGrant<F extends object = Record<never, never>> {
  readonly id: string;
  readonly organizationId: string;
  readonly kind: CreditGrantKind;
  readonly amount: number;
  readonly remaining: number;
  readonly expiresAt?: Temporal.Instant;
  /** The start of the period an allowance belongs to. */
  readonly periodStart?: Temporal.Instant;
  readonly status: CreditGrantStatus;
  readonly reason?: string;
  readonly reference?: RecordRef;
  readonly createdBy?: string;
  readonly createdAt: Temporal.Instant;
  /** The extra columns the app's schema files add, typed by `fields`. */
  readonly fields: F;
}

/** One grant a debit took credits from. */
export interface CreditSlice {
  readonly grantId: string;
  readonly amount: number;
}

/** One line of a tenant's credit history. */
export interface CreditTransaction {
  readonly id: string;
  readonly organizationId: string;
  readonly kind: CreditTransactionKind;
  /** Signed: above zero adds credits, below zero takes them away. */
  readonly amount: number;
  /** What a debit needed beyond the balance, when `enforce` is off. */
  readonly uncovered: number;
  readonly grantId?: string;
  readonly meter?: string;
  readonly quantity?: number;
  readonly slices: readonly CreditSlice[];
  readonly balanceAfter: number;
  readonly reason?: string;
  readonly actorId?: string;
  readonly createdAt: Temporal.Instant;
}

/**
 * A grant that holds part of the balance; `id` is absent on a pending
 * allowance.
 */
export interface CreditBalanceGrant {
  readonly id?: string;
  readonly kind: CreditGrantKind;
  readonly amount: number;
  readonly remaining: number;
  readonly expiresAt?: Temporal.Instant;
  readonly reason?: string;
}

/** What one meter cost in the current period. */
export interface CreditMeterUse {
  readonly meter: string;
  readonly quantity: number;
  readonly credits: number;
  readonly unit?: string;
  readonly label?: string;
}

/** A tenant's credits now. */
export interface CreditBalance {
  readonly organizationId: string;
  /** What can be spent now, the current period's allowance included. */
  readonly balance: number;
  /** The low-balance threshold; `0` for none. */
  readonly threshold: number;
  /** Whether the balance is under the threshold. */
  readonly low: boolean;
  /** The current period: the allowance's, or the month without one. */
  readonly periodStart: Temporal.Instant;
  readonly periodEnd: Temporal.Instant;
  /** The plan allowance and what is left of it this period. */
  readonly allowance?: {
    readonly amount: number;
    readonly period: CreditAllowancePeriod;
    readonly remaining: number;
  };
  /** The grants that hold the balance, the one that expires first first. */
  readonly grants: readonly CreditBalanceGrant[];
  /** What each meter cost this period, the costliest first. */
  readonly meters: readonly CreditMeterUse[];
  /** Credits used this period. */
  readonly used: number;
}

/** One priced action. */
export interface CreditLine {
  readonly meter: string;
  readonly quantity: number;
  readonly unit?: string;
  readonly label?: string;
  /** Credits per `per` units; absent when the meter has no rate. */
  readonly rate?: number;
  readonly per?: number;
  /** What the action costs, rounded up to the module's precision. */
  readonly credits: number;
  /** False for a meter without a rate, which costs nothing. */
  readonly priced: boolean;
}

/**
 * What planned actions cost. `status` is `insufficient` when the total is more
 * than the balance, `low` when the balance after would fall under the
 * threshold, else `ok`.
 */
export interface CreditEstimate {
  readonly lines: readonly CreditLine[];
  readonly total: number;
  readonly balance: number;
  readonly after: number;
  readonly shortfall: number;
  readonly threshold: number;
  readonly status: "ok" | "low" | "insufficient";
}

/** What `spend` recorded and paid. */
export interface CreditSpend {
  readonly lines: readonly CreditLine[];
  readonly total: number;
  /** False for a repeat of an idempotency key: nothing was charged. */
  readonly recorded: boolean;
  readonly balance: number;
}

/** A rate card line: what one use of a meter costs. */
export interface CreditRate {
  readonly meter: string;
  /** Credits per `per` units. */
  readonly credits: number;
  readonly per: number;
  readonly unit?: string;
  readonly label?: string;
  readonly updatedAt: Temporal.Instant;
}

/** A plan's credits per period, or one tenant's own. */
export interface CreditAllowance {
  readonly id: string;
  /** Set on a tenant's own allowance. */
  readonly organizationId?: string;
  readonly plan: string;
  readonly amount: number;
  readonly period: CreditAllowancePeriod;
  readonly createdAt: Temporal.Instant;
  /** Pass it back as `expectedVersion` to refuse a stale write. */
  readonly updatedAt: Temporal.Instant;
}

/** What `grant` takes. */
export interface CreditGrantInput<F extends object = Record<never, never>> {
  /** Default `top_up`. An `adjustment` needs a `reason`. */
  readonly kind?: "top_up" | "adjustment";
  readonly amount: number;
  /** Absent for credits that never expire. */
  readonly expiresAt?: Temporal.Instant;
  readonly reason?: string;
  /** What paid for the grant, such as an invoice or a checkout session. */
  readonly reference?: RecordRef;
  /** A repeat with the same key returns the first grant. */
  readonly requestKey?: string;
  /**
   * Runs a retried grant once, claimed through the idempotency block; needs the
   * `idempotency` option (ADR 0809).
   */
  readonly idempotencyKey?: string;
  /** Values for the extra columns of the grants table. */
  readonly fields?: Partial<F>;
}

/** What `grant`, `revoke` and a positive `adjust` return. */
export interface CreditGrantResult<F extends object = Record<never, never>> {
  readonly grant: CreditGrant<F>;
  readonly balance: number;
}

/** What `adjust` returns. */
export type CreditAdjustResult<F extends object = Record<never, never>> =
  | CreditGrantResult<F>
  | { readonly transaction: CreditTransaction; readonly balance: number };

/** What `spend` takes: the actions to pay for, and how to record them. */
export interface CreditSpendInput {
  readonly actions: readonly CreditAction[];
  /** Per call: a repeat records and charges nothing. */
  readonly idempotencyKey?: string;
  /** What used the credits, kept in usage history. */
  readonly source?: string;
  readonly metadata?: Readonly<Record<string, unknown>>;
  /** For the service role: the user who acted. */
  readonly actor?: string;
}

export interface CreditsOptions<
  S extends StandardSchemaV1 | undefined = undefined,
> extends BlockOptions {
  /**
   * A Standard Schema for the grant's extra columns (columns the app's schema
   * files add to the table), keyed by database name.
   */
  readonly fields?: S;
  /** `withBlockHooks` hooks around the client's methods. */
  readonly hooks?: NoInfer<BlockHooks<Credits<FieldsOf<S>>>>;
  /** Receives the errors `after` hooks throw. Default: `console`. */
  readonly logger?: Logger;
  /**
   * Claims the `idempotencyKey` of `grant`, `setRate` and `setAllowance`:
   * `createIdempotency(...)`.
   */
  readonly idempotency?: IdempotencyClaims | undefined;
}

/** The credit account as `setThreshold` left it. */
export interface CreditThreshold {
  readonly threshold: number;
  readonly balance: number;
  /** Pass it back as `expectedVersion` to refuse a stale write. */
  readonly updatedAt: Temporal.Instant;
}

/** The `credits` SQL module as typed calls. */
export interface Credits<F extends object = Record<never, never>> {
  /**
   * The tenant's balance, its grants and what each meter used this period.
   * Needs `credits.read`.
   */
  balance(): AsyncResult<CreditBalance>;
  /** Prices planned actions against the balance. Needs `credits.read`. */
  estimate(actions: readonly CreditAction[]): AsyncResult<CreditEstimate>;
  /**
   * `estimate`, but fails with `quota_exceeded` (hint `CREDITS_INSUFFICIENT`)
   * when the balance is short. A `low` status passes, so the caller can warn
   * and go on.
   */
  check(actions: readonly CreditAction[]): AsyncResult<CreditEstimate>;
  /**
   * Records the actions on their usage meters and pays for them, all or none.
   * Fails with `quota_exceeded` when the balance is short and the module
   * enforces it. Needs `usage.record`.
   */
  spend(input: CreditSpendInput): AsyncResult<CreditSpend>;
  /** Grants credits. Service role or platform staff with `credits.grant`. */
  grant(input: CreditGrantInput<F>): AsyncResult<CreditGrantResult<F>>;
  /**
   * Corrects the balance with a reason: above zero grants an adjustment, below
   * zero takes credits away. Service role or platform staff.
   */
  adjust(input: {
    readonly amount: number;
    readonly reason: string;
    readonly requestKey?: string;
  }): AsyncResult<CreditAdjustResult<F>>;
  /** Revokes a grant, such as a refunded pack. Service role or platform staff. */
  revoke(input: {
    readonly grantId: string;
    readonly reason?: string;
  }): AsyncResult<CreditGrantResult<F>>;
  /**
   * Expires grants past their date, for a scheduled job on the service
   * transport. Returns how many it expired.
   */
  expireDue(options?: { readonly limit?: number }): AsyncResult<number>;
  /** The tenant's grants, newest first. Needs `credits.read`. */
  grants(options?: {
    readonly includeClosed?: boolean;
  }): AsyncResult<readonly CreditGrant<F>[]>;
  /** The tenant's credit history, newest first. Needs `credits.read`. */
  history(options?: {
    readonly limit?: number;
    readonly before?: Temporal.Instant;
  }): AsyncResult<readonly CreditTransaction[]>;
  /**
   * Sets the balance under which the tenant's credit managers are notified;
   * `null` goes back to the module default. Needs `credits.manage`.
   */
  setThreshold(
    threshold: number | null,
    options?: {
      /**
       * The account's `updatedAt` as you read it. The write is refused with a
       * `STALE_WRITE` conflict when the account changed since (ADR 0809).
       */
      readonly expectedVersion?: Temporal.Instant;
    },
  ): AsyncResult<CreditThreshold>;
  /** The rate card. Every signed-in user may read it. */
  rates(): AsyncResult<readonly CreditRate[]>;
  /** Sets a meter's price. Service role or platform staff. */
  setRate(input: {
    readonly meter: string;
    readonly credits: number;
    readonly per?: number;
    readonly unit?: string;
    readonly label?: string;
    /**
     * The rate's `updatedAt` as you read it. The write is refused with a
     * `STALE_WRITE` conflict when the rate changed since (ADR 0809).
     */
    readonly expectedVersion?: Temporal.Instant;
    /** Runs a retried call once; needs the `idempotency` option. */
    readonly idempotencyKey?: string;
  }): AsyncResult<CreditRate>;
  /** Removes a meter from the rate card. Service role or platform staff. */
  deleteRate(meter: string): AsyncResult<boolean>;
  /**
   * The allowances of every plan and tenant, or with `organizationId`, the
   * plans' and that tenant's. Service role or platform staff.
   */
  allowances(options?: {
    readonly organizationId?: string;
  }): AsyncResult<readonly CreditAllowance[]>;
  /**
   * Sets the credits a plan (`*` for every tenant) grants per period, or with
   * `organizationId`, one tenant's own. Service role or platform staff.
   */
  setAllowance(input: {
    readonly organizationId?: string;
    readonly plan: string;
    readonly amount: number;
    readonly period?: CreditAllowancePeriod;
    /**
     * The allowance's `updatedAt` as you read it. The write is refused with a
     * `STALE_WRITE` conflict when the allowance changed since (ADR 0809).
     */
    readonly expectedVersion?: Temporal.Instant;
    /** Runs a retried call once; needs the `idempotency` option. */
    readonly idempotencyKey?: string;
  }): AsyncResult<CreditAllowance>;
  /** Removes an allowance. Service role or platform staff. */
  deleteAllowance(input: {
    readonly organizationId?: string;
    readonly plan: string;
  }): AsyncResult<boolean>;
}
