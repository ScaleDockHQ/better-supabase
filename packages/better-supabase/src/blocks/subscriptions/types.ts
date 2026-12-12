import type { Money } from "../../commerce/money.ts";
import type {
  AnyPaymentProvider,
  CreateMandateInput,
  Mandate,
  PaymentDecline,
  PaymentEvent,
  PaymentMethod,
  RetrySchedule,
} from "../../commerce/payments.ts";
import type { ExtraFields, FieldsOf } from "../../core/block-fields.ts";
import type {
  Count,
  FacetResult,
  ListPage,
  PageOptions,
} from "../../core/block-helpers.ts";
import type { BlockHooks } from "../../core/block-hooks.ts";
import type { CountOptions, FacetOptions } from "../../core/entity-list.ts";
import type { DbError } from "../../core/errors.ts";
import type { IdempotencyClaims } from "../../core/idempotent-write.ts";
import type { Logger } from "../../core/logger.ts";
import type { AsyncResult } from "../../core/result.ts";
import type { StandardSchemaV1 } from "../../core/standard.ts";
import type { RecordRef } from "../../schema/types.ts";
import type { BlockOptions } from "../shared.ts";

/** Where a subscription is: not started, billing, on hold, or over. */
export type SubscriptionStatus = "draft" | "active" | "paused" | "closed";

/** The unit of a plan's billing period. */
export type SubscriptionIntervalUnit = "week" | "month" | "year";

/** `prepaid` bills a period at its start, `postpaid` at its end. */
export type SubscriptionBillingMode = "prepaid" | "postpaid";

/** Where a period's automatic charge is. */
export type SubscriptionChargeStatus =
  | "none"
  | "pending"
  | "retry"
  | "succeeded"
  | "failed"
  | "reversed";

/** What a dated change does to a subscription. */
export type SubscriptionChangeKind =
  | "price"
  | "quantity"
  | "add_line"
  | "remove_line"
  | "plan"
  | "termination"
  | "upsell"
  | "index_correction";

export type SubscriptionChangeStatus = "scheduled" | "applied" | "cancelled";

export interface SubscriptionsOptions<
  S extends StandardSchemaV1 | undefined = undefined,
> extends BlockOptions {
  /**
   * Charges saved methods and mandates for `collect`. It needs a provider with
   * `apiVersion` 2.
   */
  readonly payments?: AnyPaymentProvider;
  /**
   * When to try a failed charge again. Default `{ afterDays: [3, 5, 7] }`: a
   * retryable decline is tried again after 3, then 5, then 7 days, and the
   * subscription goes into exception after that.
   */
  readonly retry?: RetrySchedule;
  /**
   * A Standard Schema for the subscription's extra columns (columns the app's
   * schema files add to the table), keyed by database name. It types and parses
   * them on reads, and validates them on `create`.
   */
  readonly fields?: S;
  /** `withBlockHooks` hooks around the client's methods. */
  readonly hooks?: NoInfer<BlockHooks<Subscriptions<FieldsOf<S>>>>;
  /** Receives the errors `after` hooks throw. Default: `console`. */
  readonly logger?: Logger;
  /** Claims `create({ idempotencyKey })`: `createIdempotency(...)`. */
  readonly idempotency?: IdempotencyClaims | undefined;
  /**
   * Runs after a charge fails and was recorded: send the dunning email, open a
   * task. A throw is logged and never changes the result.
   */
  readonly onChargeFailed?: (
    failed: SubscriptionChargeError,
  ) => void | Promise<void>;
}

/** What `onChargeFailed` gets. */
export interface SubscriptionChargeError {
  readonly subscriptionId: string;
  readonly periodId: string;
  readonly invoiceId: string;
  readonly attempt: number;
  readonly failure: PaymentDecline;
  /** Null when no try is left and the subscription is now in exception. */
  readonly nextAttemptAt: Temporal.Instant | null;
}

/** One price of a plan in a pricelist and currency. */
export interface SubscriptionPlanPrice {
  readonly pricelist: string;
  readonly price: Money;
}

/** What a tenant sells on repeat: a price per period. */
export interface SubscriptionPlan {
  readonly id: string;
  readonly organizationId: string;
  readonly code: string;
  readonly name: string;
  readonly description?: string;
  readonly price: Money;
  readonly intervalUnit: SubscriptionIntervalUnit;
  readonly intervalCount: number;
  readonly billingMode: SubscriptionBillingMode;
  /** Bills a first stub period up to the next period start. */
  readonly alignToPeriodStart: boolean;
  /** Days past the due date before dunning starts. */
  readonly graceDays: number;
  /** Closes the subscription after an invoice is this many days overdue. */
  readonly closeAfterDays?: number;
  /** Days until an invoice is due. */
  readonly termsDays?: number;
  readonly active: boolean;
  readonly prices: readonly SubscriptionPlanPrice[];
  readonly metadata: Readonly<Record<string, unknown>>;
  readonly createdAt: Temporal.Instant;
  readonly updatedAt: Temporal.Instant;
}

export interface SubscriptionPlanInput {
  /** Set to update a plan; leave out to create one. */
  readonly id?: string;
  /** Makes a retry of a create return the first plan (`idempotency` option). */
  readonly idempotencyKey?: string | undefined;
  /**
   * The plan's `updatedAt` as you read it, for an update; a newer plan is a
   * `STALE_WRITE` conflict.
   */
  readonly expectedVersion?: Temporal.Instant;
  readonly code: string;
  readonly name: string;
  readonly description?: string;
  /** Per billing period. */
  readonly price: Money;
  readonly intervalUnit?: SubscriptionIntervalUnit;
  readonly intervalCount?: number;
  readonly billingMode?: SubscriptionBillingMode;
  readonly alignToPeriodStart?: boolean;
  readonly graceDays?: number;
  readonly closeAfterDays?: number;
  readonly termsDays?: number;
  readonly active?: boolean;
  readonly metadata?: Readonly<Record<string, unknown>>;
}

/** An extra line of a subscription, such as a seat or an add-on. */
export interface SubscriptionAddonInput {
  readonly description: string;
  readonly quantity?: number;
  readonly unitPrice: Money;
}

export interface SubscriptionInput {
  readonly planId: string;
  /** Makes a retry return the first result (`idempotency` option). */
  readonly idempotencyKey?: string | undefined;
  /** The customer. */
  readonly party: RecordRef;
  /** Whether invoices go to a `company` (default) or a `contact`. */
  readonly partyRole?: "company" | "contact";
  readonly title?: string;
  /** The first day of service. Default today. */
  readonly startDate?: Temporal.PlainDate;
  /** The last day of service, when known up front. */
  readonly endDate?: Temporal.PlainDate;
  /** A price in this currency, which the plan must have a price for. */
  readonly currency?: string;
  readonly pricelist?: string;
  readonly quantity?: number;
  readonly addons?: readonly SubscriptionAddonInput[];
  /** Charge each invoice to the saved method with `collect`. */
  readonly autopay?: boolean;
  readonly customerRef?: string;
  readonly paymentMethodRef?: string;
  readonly mandateRef?: string;
  readonly metadata?: Readonly<Record<string, unknown>>;
  readonly fields?: ExtraFields;
}

/** A customer's subscription to a plan. */
export interface Subscription<F extends object = Record<never, never>> {
  readonly id: string;
  readonly organizationId: string;
  readonly planId: string;
  readonly party: RecordRef;
  readonly partyRole: "company" | "contact";
  readonly title: string;
  readonly status: SubscriptionStatus;
  readonly currency: string;
  readonly pricelist: string;
  readonly billingMode: SubscriptionBillingMode;
  readonly intervalUnit: SubscriptionIntervalUnit;
  readonly intervalCount: number;
  readonly alignToPeriodStart: boolean;
  readonly startDate: Temporal.PlainDate;
  readonly anchorDate: Temporal.PlainDate;
  /** The period the next run bills; `-1` is the stub before the first one. */
  readonly periodNo: number;
  readonly nextInvoiceDate?: Temporal.PlainDate;
  /** The last day of service. */
  readonly endDate?: Temporal.PlainDate;
  readonly pausedAt?: Temporal.Instant;
  readonly resumesOn?: Temporal.PlainDate;
  readonly closedAt?: Temporal.Instant;
  readonly closeReason?: string;
  /** A failed charge with no try left: the run skips it until `clearException`. */
  readonly inException: boolean;
  readonly exceptionReason?: string;
  readonly exceptionSince?: Temporal.Instant;
  readonly autopay: boolean;
  readonly customerRef?: string;
  readonly paymentMethodRef?: string;
  readonly mandateRef?: string;
  /** What one period costs now: the sum of the open lines. */
  readonly recurringAmount: Money;
  readonly metadata: Readonly<Record<string, unknown>>;
  readonly fields: F;
  readonly createdBy?: string;
  readonly createdAt: Temporal.Instant;
  readonly updatedAt: Temporal.Instant;
}

export interface SubscriptionLine {
  readonly id: string;
  readonly subscriptionId: string;
  readonly kind: "plan" | "addon";
  readonly description: string;
  readonly quantity: number;
  readonly unitPrice: Money;
  readonly startsOn: Temporal.PlainDate;
  readonly endsOn?: Temporal.PlainDate;
}

/** One billing period, with the invoice and charge it led to. */
export interface SubscriptionPeriod {
  readonly id: string;
  readonly subscriptionId: string;
  readonly periodNo: number;
  readonly periodStart: Temporal.PlainDate;
  /** The day the period ends, exclusive. */
  readonly periodEnd: Temporal.PlainDate;
  readonly nominalDays: number;
  readonly invoiceId?: string;
  readonly recurringAmount: Money;
  readonly amount: Money;
  readonly invoicedOn?: Temporal.PlainDate;
  readonly chargeStatus: SubscriptionChargeStatus;
  readonly attempts: number;
  readonly nextAttemptAt?: Temporal.Instant;
  readonly paymentRef?: string;
  readonly failureReason?: string;
  readonly paidAt?: Temporal.Instant;
}

export interface SubscriptionEntry {
  readonly id: string;
  readonly subscriptionId: string;
  readonly type: string;
  readonly data: Readonly<Record<string, unknown>>;
  readonly actorId?: string;
  readonly occurredAt: Temporal.Instant;
}

/** A dated change, applied when its day comes. */
export interface SubscriptionChange {
  readonly id: string;
  readonly subscriptionId: string;
  readonly kind: SubscriptionChangeKind;
  readonly effectiveOn: Temporal.PlainDate;
  readonly status: SubscriptionChangeStatus;
  readonly payload: Readonly<Record<string, unknown>>;
  /** Charged at once with the change, when it was. */
  readonly amount?: Money;
  readonly invoiceId?: string;
  readonly createdAt: Temporal.Instant;
  readonly appliedAt?: Temporal.Instant;
}

/** What `change` takes. */
export type SubscriptionChangeInput =
  | {
      readonly kind: "price";
      readonly lineId?: string;
      readonly unitPrice?: Money;
      /** A percentage in basis points instead of a price: 300 is 3 percent. */
      readonly percentBps?: number;
      readonly effectiveOn: Temporal.PlainDate;
    }
  | {
      readonly kind: "quantity";
      readonly lineId?: string;
      readonly quantity: number;
      readonly effectiveOn: Temporal.PlainDate;
    }
  | {
      readonly kind: "add_line";
      readonly description: string;
      readonly quantity?: number;
      readonly unitPrice: Money;
      readonly effectiveOn: Temporal.PlainDate;
    }
  | {
      readonly kind: "remove_line";
      readonly lineId: string;
      readonly effectiveOn: Temporal.PlainDate;
    }
  | {
      readonly kind: "plan";
      readonly planId: string;
      readonly effectiveOn: Temporal.PlainDate;
    }
  | {
      /**
       * Corrects past periods for an index: they bill once, on the next
       * invoice.
       */
      readonly kind: "index_correction";
      readonly percentBps: number;
      readonly effectiveOn: Temporal.PlainDate;
    };

/** One invoice a billing run created, or would create for a pro forma. */
export interface BilledSubscriptionPeriod {
  readonly subscriptionId: string;
  /** Absent in a pro forma. */
  readonly periodId?: string;
  readonly periodStart: Temporal.PlainDate;
  readonly periodEnd: Temporal.PlainDate;
  readonly invoiceId?: string;
  readonly amount: Money;
  readonly autopay: boolean;
}

export interface SubscriptionBillingRun {
  readonly proForma: boolean;
  readonly asOf: Temporal.PlainDate;
  readonly invoices: readonly BilledSubscriptionPeriod[];
  /** Subscriptions the run left out, with why. */
  readonly skipped: readonly {
    readonly subscriptionId: string;
    readonly reason: string;
  }[];
}

export interface BillingRunOptions {
  /** Bills what is due on this day. Default today. */
  readonly asOf?: Temporal.PlainDate;
  /** Runs every step and rolls it back: nothing is created. */
  readonly proForma?: boolean;
  readonly subscriptionId?: string;
  /** Overrides the block's `issue` option for this run. */
  readonly issue?: boolean;
}

/** A period waiting for its charge. */
export interface SubscriptionChargeDue {
  readonly periodId: string;
  readonly subscriptionId: string;
  readonly invoiceId: string;
  readonly amount: Money;
  readonly attempt: number;
  readonly customerRef?: string;
  readonly paymentMethodRef?: string;
  readonly periodStart: Temporal.PlainDate;
  readonly periodEnd: Temporal.PlainDate;
  readonly title: string;
}

/** What `collect` did with one period. */
export type SubscriptionCollectOutcome =
  | {
      readonly kind: "charged";
      readonly due: SubscriptionChargeDue;
      readonly period: SubscriptionPeriod;
    }
  | {
      readonly kind: "failed";
      readonly due: SubscriptionChargeDue;
      readonly period: SubscriptionPeriod;
      readonly failure: PaymentDecline;
      readonly nextAttemptAt?: Temporal.Instant;
    }
  | {
      /** The provider has not settled it; a webhook event does. */
      readonly kind: "pending";
      readonly due: SubscriptionChargeDue;
    }
  | {
      readonly kind: "skipped";
      readonly due: SubscriptionChargeDue;
      readonly reason: string;
    }
  | {
      readonly kind: "error";
      readonly due: SubscriptionChargeDue;
      readonly error: DbError;
    };

/** What `handlePaymentEvent` did with one provider event. */
export type SubscriptionPaymentOutcome =
  | {
      readonly event: string;
      readonly kind: "recorded";
      readonly period: SubscriptionPeriod;
    }
  | {
      readonly event: string;
      readonly kind: "ignored";
      readonly reason: string;
    };

export interface SubscriptionSchedulePeriod {
  readonly periodNo: number;
  readonly periodStart: Temporal.PlainDate;
  readonly periodEnd: Temporal.PlainDate;
  readonly invoiceOn: Temporal.PlainDate;
  readonly amount: Money;
}

/** Recurring revenue and churn for one day. */
export interface SubscriptionMetrics {
  readonly asOf: Temporal.PlainDate;
  /**
   * Monthly and annual recurring revenue per currency, from active
   * subscriptions.
   */
  readonly currencies: readonly {
    readonly currency: string;
    readonly mrr: Money;
    readonly arr: Money;
    readonly subscriptions: number;
  }[];
  readonly active: number;
  readonly paused: number;
  readonly inException: number;
  /** Started in the last 30 days. */
  readonly new: number;
  /** Closed in the last 30 days. */
  readonly churned: number;
  /** Subscriptions that began the 30 days started. */
  readonly opening: number;
  /** One minus churned over opening; absent with no opening base. */
  readonly retention?: number;
}

export interface SubscriptionListOptions {
  readonly status?: SubscriptionStatus | readonly SubscriptionStatus[];
  readonly planId?: string;
  readonly party?: RecordRef;
  readonly inException?: boolean;
  readonly search?: string;
  readonly pageSize?: number;
}

export interface SubscriptionPaymentInput {
  readonly autopay?: boolean;
  readonly customerRef?: string | null;
  readonly paymentMethodRef?: string | null;
  readonly mandateRef?: string | null;
}

export interface Subscriptions<F extends object = Record<never, never>> {
  /** Creates or updates a plan. Needs `subscriptions.manage`. */
  savePlan(input: SubscriptionPlanInput): AsyncResult<SubscriptionPlan>;
  /** A plan's price in another pricelist or currency. */
  setPlanPrice(input: {
    readonly planId: string;
    readonly pricelist?: string;
    readonly price: Money;
  }): AsyncResult<SubscriptionPlan>;
  plans(options?: {
    readonly includeInactive?: boolean;
  }): AsyncResult<readonly SubscriptionPlan[]>;
  /** Creates a draft subscription from a plan. Needs `subscriptions.manage`. */
  create(input: SubscriptionInput): AsyncResult<Subscription<F>>;
  /** Starts a draft: the first period is due from the start date. */
  activate(input: {
    readonly subscriptionId: string;
    readonly on?: Temporal.PlainDate;
  }): AsyncResult<Subscription<F>>;
  /** Stops billing until `resumeOn`, or until `resume`. */
  pause(input: {
    readonly subscriptionId: string;
    readonly resumeOn?: Temporal.PlainDate;
    readonly reason?: string;
  }): AsyncResult<Subscription<F>>;
  resume(input: {
    readonly subscriptionId: string;
    readonly on?: Temporal.PlainDate;
  }): AsyncResult<Subscription<F>>;
  /**
   * Ends the subscription on a day: the current period bills in full and the
   * last one by the days it serves. Later price changes are refused.
   */
  terminate(input: {
    readonly subscriptionId: string;
    readonly endDate: Temporal.PlainDate;
    readonly reason?: string;
  }): AsyncResult<Subscription<F>>;
  cancelTermination(subscriptionId: string): AsyncResult<Subscription<F>>;
  /** Closes now. A subscription with unbilled service needs `force`. */
  close(input: {
    readonly subscriptionId: string;
    readonly reason?: string;
    readonly force?: boolean;
  }): AsyncResult<Subscription<F>>;
  /**
   * Starts a new term after an end date: clears the end date and keeps billing,
   * or sets a new one with `endDate`.
   */
  renew(input: {
    readonly subscriptionId: string;
    readonly endDate?: Temporal.PlainDate;
    readonly reprice?: boolean;
  }): AsyncResult<Subscription<F>>;
  /** Schedules a dated change. */
  change(input: {
    readonly subscriptionId: string;
    readonly change: SubscriptionChangeInput;
  }): AsyncResult<SubscriptionChange>;
  /**
   * Adds a line now and bills the rest of the current period at once. The
   * change carries the charged `amount` and its `invoiceId`.
   */
  upsell(input: {
    readonly subscriptionId: string;
    readonly line: SubscriptionAddonInput;
    readonly on?: Temporal.PlainDate;
  }): AsyncResult<SubscriptionChange>;
  /** Clears the exception so the run bills the subscription again. */
  clearException(subscriptionId: string): AsyncResult<Subscription<F>>;
  /** Sets the customer's saved method and whether `collect` charges it. */
  setPayment(input: {
    readonly subscriptionId: string;
    readonly payment: SubscriptionPaymentInput;
  }): AsyncResult<Subscription<F>>;
  /**
   * Creates a mandate with the payments provider and saves its method and
   * reference on the subscription. Needs a provider with saved methods.
   */
  createMandate(input: {
    readonly subscriptionId: string;
    readonly mandate: CreateMandateInput;
    readonly autopay?: boolean;
  }): AsyncResult<{
    readonly mandate: Mandate;
    readonly subscription: Subscription<F>;
  }>;
  /** The customer's saved methods at the provider. */
  paymentMethods(customer: string): AsyncResult<readonly PaymentMethod[]>;
  setDefaultMethod(input: {
    readonly customer: string;
    readonly paymentMethod: string;
  }): AsyncResult<PaymentMethod>;
  /**
   * Bills every subscription due: one invoice per period, issued through the
   * invoices block. Running it twice for the same day creates nothing new.
   * Needs `subscriptions.collect`.
   */
  bill(options?: BillingRunOptions): AsyncResult<SubscriptionBillingRun>;
  /** The periods waiting for an automatic charge. */
  dueCharges(options?: {
    readonly asOf?: Temporal.Instant;
    readonly maxRows?: number;
  }): AsyncResult<readonly SubscriptionChargeDue[]>;
  /**
   * Charges each due period's invoice to the subscription's saved method and
   * records the outcome. A decline goes on the retry schedule; with none left
   * the subscription goes into exception and `onChargeFailed` runs.
   */
  collect(options?: {
    readonly asOf?: Temporal.Instant;
    readonly maxRows?: number;
  }): AsyncResult<readonly SubscriptionCollectOutcome[]>;
  /** Records a provider's event for a charge: success, failure or reversal. */
  handlePaymentEvent(
    event: PaymentEvent,
  ): AsyncResult<SubscriptionPaymentOutcome>;
  /** Closes subscriptions whose invoices stayed unpaid past the plan's limit. */
  closeOverdue(options?: {
    readonly asOf?: Temporal.PlainDate;
  }): AsyncResult<readonly string[]>;
  /** The periods the subscription will bill next, without creating any. */
  schedule(input: {
    readonly subscriptionId: string;
    readonly periods?: number;
  }): AsyncResult<readonly SubscriptionSchedulePeriod[]>;
  metrics(options?: {
    readonly asOf?: Temporal.PlainDate;
  }): AsyncResult<SubscriptionMetrics>;
  /** Needs `subscriptions.read`. */
  get(subscriptionId: string): AsyncResult<Subscription<F>>;
  /** Newest first. A capped convenience; `subscriptionPage` pages by keyset. */
  list(
    options?: SubscriptionListOptions,
  ): AsyncResult<readonly Subscription<F>[]>;
  subscriptionPage(
    options?: PageOptions,
  ): AsyncResult<ListPage<Subscription<F>>>;
  subscriptionFacets(
    options?: FacetOptions,
  ): AsyncResult<readonly FacetResult[]>;
  subscriptionCount(options?: CountOptions): AsyncResult<Count>;
  lines(subscriptionId: string): AsyncResult<readonly SubscriptionLine[]>;
  periods(subscriptionId: string): AsyncResult<readonly SubscriptionPeriod[]>;
  /** The subscription's history, oldest first. */
  events(subscriptionId: string): AsyncResult<readonly SubscriptionEntry[]>;
  changes(subscriptionId: string): AsyncResult<readonly SubscriptionChange[]>;
}
