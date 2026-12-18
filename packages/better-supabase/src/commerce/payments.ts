import type { DbError } from "../core/errors.ts";
import type { AsyncResult } from "../core/result.ts";
import type { WebhookInput } from "../core/signatures.ts";
import type { Money } from "./money.ts";

import { dbError } from "../core/errors.ts";
import { isMoney } from "./money.ts";

/**
 * Where a payment stands. `requires_action`: the customer still has to act
 * (pick a method, confirm, pass 3-D Secure). `authorized`: the funds are held
 * and wait for `capture`.
 */
export type PaymentStatus =
  | "requires_action"
  | "processing"
  | "authorized"
  | "succeeded"
  | "failed"
  | "canceled";

export interface Payment {
  /** The provider's id, stored with the order as its payment reference. */
  readonly id: string;
  /** The provider's `name`. */
  readonly provider: string;
  readonly status: PaymentStatus;
  readonly amount: Money;
  /** What was captured so far; zero until the payment succeeds. */
  readonly captured: Money;
  /** What was refunded so far. */
  readonly refunded: Money;
  /** The order or cart the payment is for, as `createPayment` got it. */
  readonly reference: string;
  /**
   * The secret a client confirms the payment with (Stripe's `client_secret`).
   * Hand it to the paying browser only; never store or log it.
   */
  readonly clientSecret?: string;
  /** Where to send the customer to finish, when the provider redirects. */
  readonly redirectUrl?: string;
  readonly metadata: Readonly<Record<string, string>>;
}

export interface CreatePaymentInput {
  /** More than zero, in a currency the provider charges. */
  readonly amount: Money;
  /** The order or cart this pays for. Webhook events carry it back. */
  readonly reference: string;
  /** `manual` holds the funds until `capture`. Defaults to `automatic`. */
  readonly capture?: "automatic" | "manual";
  /** The provider's customer id. */
  readonly customer?: string;
  readonly description?: string;
  /** Where a redirecting payment method returns the customer. */
  readonly returnUrl?: string;
  readonly metadata?: Readonly<Record<string, string>>;
}

export interface PaymentCallOptions {
  /** The same key returns the first call's result instead of paying twice. */
  readonly idempotencyKey?: string;
  readonly signal?: AbortSignal;
}

export type RefundStatus = "pending" | "succeeded" | "failed" | "canceled";

export interface Refund {
  readonly id: string;
  readonly paymentId: string;
  readonly amount: Money;
  readonly status: RefundStatus;
}

export interface RefundInput {
  /** Defaults to what is left of the captured amount. */
  readonly amount?: Money;
  readonly reason?: string;
}

export type PaymentEventType =
  | "payment.reversed"
  | "payment.requires_action"
  | "payment.processing"
  | "payment.authorized"
  | "payment.succeeded"
  | "payment.failed"
  | "payment.canceled"
  | "refund.pending"
  | "refund.succeeded"
  | "refund.failed"
  | "refund.canceled";

/** A provider's webhook event in one shape for every provider. */
export interface PaymentEvent {
  /**
   * The provider's event id. A redelivered event repeats it, so key the
   * handling on it (the webhook inbox and the `idempotency` module do).
   */
  readonly id: string;
  readonly type: PaymentEventType;
  readonly paymentId: string;
  /** The connected account id (e.g. Stripe `acct_...`), when scoped. */
  readonly accountId?: string;
  /** The payment's `reference`, when the event carries it. */
  readonly reference?: string;
  /** The payment's amount, or the refund's for `refund.*`. */
  readonly amount?: Money;
  readonly refundId?: string;
  /** Why a `payment.failed` event failed, in the shared vocabulary. */
  readonly failure?: PaymentDecline;
  /** Why a `payment.reversed` event came back, in the shared vocabulary. */
  readonly reversal?: PaymentReversal;
  readonly occurredAt: Temporal.Instant;
}

/**
 * Why a charge failed, the same for every provider. Only a provider's own
 * `code` keeps the raw reason.
 */
export type PaymentFailureReason =
  | "insufficient_funds"
  | "card_declined"
  | "expired_method"
  | "authentication_required"
  | "mandate_invalid"
  | "account_closed"
  | "invalid_account"
  | "processing_error"
  | "other";

export interface PaymentDecline {
  readonly reason: PaymentFailureReason;
  /** The provider's own code, such as Stripe's `insufficient_funds`. */
  readonly code?: string;
  readonly message?: string;
  /**
   * Whether trying the same method again can work: a short balance can, a
   * closed account or a revoked mandate can't. `retryAfter` uses it.
   */
  readonly retryable: boolean;
}

/**
 * Why money came back after it was collected, the same for every provider. A
 * SEPA return or a card dispute maps to one of these; `code` keeps the raw
 * reason code (`MD06`, `debit_not_authorized`).
 */
export type PaymentReversalReason =
  | "refund_requested"
  | "unauthorized"
  | "no_mandate"
  | "debtor_refused"
  | "insufficient_funds"
  | "account_closed"
  | "disputed"
  | "other";

export interface PaymentReversal {
  readonly reason: PaymentReversalReason;
  readonly code?: string;
  readonly message?: string;
}

export type MandateScheme = "sepa_core" | "sepa_b2b";

/** SEPA sequence types: first, recurrent, one-off and final collection. */
export type SequenceType = "FRST" | "RCUR" | "OOFF" | "FNAL";

export type MandateStatus = "pending" | "active" | "inactive";

/**
 * A customer's authorization to collect money from their account. For SEPA it
 * carries the fields a direct debit file needs: the unique mandate reference
 * and the signature date.
 */
export interface Mandate {
  readonly id: string;
  readonly provider: string;
  readonly scheme: MandateScheme;
  readonly status: MandateStatus;
  /** The unique mandate reference (`MndtId`) a debit file names. */
  readonly reference: string;
  readonly customer: string;
  /** The saved method the mandate authorizes. */
  readonly paymentMethodId: string;
  /** The day the debtor signed or accepted the mandate. */
  readonly signedOn: Temporal.PlainDate;
  /** The sequence type of the next collection under it. */
  readonly sequence: SequenceType;
  /**
   * Days before a collection the debtor is told. SEPA's default is 14 unless
   * agreed otherwise.
   */
  readonly preNotificationDays: number;
  /** Client secret for an in-progress redirect setup such as iDEAL. */
  readonly clientSecret?: string;
  /** Redirect URL for an in-progress mandate setup such as iDEAL. */
  readonly redirectUrl?: string;
  /** Initial setup payment id (e.g. PaymentIntent id for iDEAL mandate setup). */
  readonly setupPaymentId?: string;
}

/** How a SEPA Direct Debit mandate is set up. */
export type MandateSetupMethod = "sepa_debit" | "ideal";

export interface CreateMandateInput {
  /** The provider's customer id. */
  readonly customer: string;
  readonly scheme: MandateScheme;
  /** The debtor's IBAN. Or pass `paymentMethod` for one already saved. */
  readonly iban?: string;
  readonly paymentMethod?: string;
  readonly accountHolder: string;
  /** What the debtor accepted the mandate from: their address and browser. */
  readonly acceptance: {
    readonly ipAddress: string;
    readonly userAgent: string;
    readonly acceptedAt?: Temporal.Instant;
  };
  /** Days of pre-notification agreed with the debtor. Defaults to 14. */
  readonly preNotificationDays?: number;
}

export type PaymentMethodType = "card" | "sepa_debit";

/** A method saved with a customer, without anything that could charge it. */
export interface PaymentMethod {
  readonly id: string;
  readonly provider: string;
  readonly customer: string;
  readonly type: PaymentMethodType;
  /** The last four digits of the card or IBAN. */
  readonly last4: string;
  /** The card brand, or the IBAN's country for a debit. */
  readonly brand?: string;
  /** Card expiry, as `YYYY-MM`. */
  readonly expires?: string;
  /** The mandate that authorizes a debit method. */
  readonly mandateId?: string;
  readonly isDefault: boolean;
}

/**
 * When to try again after a failure: `afterDays[0]` days after the first failed
 * attempt, `afterDays[1]` after the second, and so on. Once it is spent the
 * charge is final.
 */
export interface RetrySchedule {
  readonly afterDays: readonly number[];
}

export interface ChargeSavedMethodInput {
  /** More than zero, in a currency the method is charged in. */
  readonly amount: Money;
  /** The invoice or period this pays for. Webhook events carry it back. */
  readonly reference: string;
  readonly customer: string;
  /** Defaults to the customer's default method. */
  readonly paymentMethod?: string;
  readonly description?: string;
  readonly metadata?: Readonly<Record<string, string>>;
  /** Which try this is, counting from 1. Defaults to 1. */
  readonly attempt?: number;
  /** Sets `nextAttemptAt` on a retryable failure. */
  readonly retry?: RetrySchedule;
  /** The clock for `nextAttemptAt`, for tests. Defaults to now. */
  readonly now?: Temporal.Instant;
}

/**
 * What a saved-method charge came to. A decline is a result, not an error, so a
 * billing run can record `failure` and `nextAttemptAt` and go on; the `Result`
 * itself fails for input the provider refuses or a network error.
 */
export interface SavedCharge {
  readonly payment: Payment;
  readonly attempt: number;
  /** Set when the charge failed. */
  readonly failure?: PaymentDecline;
  /**
   * When to try again, set when the failure is retryable and the schedule has a
   * slot left.
   */
  readonly nextAttemptAt?: Temporal.Instant;
}

/**
 * The next try for a failed charge: `now` plus the schedule's delay for the
 * `attempt` that just failed, or nothing for a failure that can't succeed later
 * or a spent schedule.
 */
export function retryAfter(
  failure: PaymentDecline,
  attempt: number,
  schedule: RetrySchedule | undefined,
  now: Temporal.Instant,
): Temporal.Instant | undefined {
  const days = schedule?.afterDays[attempt - 1];

  if (!failure.retryable || days === undefined || days <= 0) {
    return undefined;
  }

  return now.add({ hours: days * 24 });
}

/**
 * Takes payments for orders. Versioned: a breaking change ships a new
 * `apiVersion`. Every method returns a `Result`: `invalid_input` for an amount
 * the provider can't charge or a refund above what was captured, `not_found`
 * for an unknown payment, `unauthorized` for a webhook whose signature fails,
 * and `raised` with the hint `PAYMENT_DECLINED` when the provider declines.
 */
export interface PaymentProvider {
  readonly apiVersion: 1;
  readonly name: string;
  createPayment(
    input: CreatePaymentInput,
    options?: PaymentCallOptions,
  ): AsyncResult<Payment>;
  /** Captures an authorized payment, all of it unless `amount` is less. */
  capture(
    paymentId: string,
    input?: { readonly amount?: Money },
    options?: PaymentCallOptions,
  ): AsyncResult<Payment>;
  refund(
    paymentId: string,
    input?: RefundInput,
    options?: PaymentCallOptions,
  ): AsyncResult<Refund>;
  /**
   * Verifies a webhook delivery with the provider's secret and returns its
   * events, none for types the contract doesn't cover.
   */
  parseWebhook(input: WebhookInput): AsyncResult<readonly PaymentEvent[]>;
  /** Releases a payment that was not captured yet. */
  cancel?(
    paymentId: string,
    options?: PaymentCallOptions,
  ): AsyncResult<Payment>;
  get?(
    paymentId: string,
    options?: { readonly signal?: AbortSignal },
  ): AsyncResult<Payment>;
}

/**
 * `PaymentProvider` at `apiVersion: 2`: everything in version 1 plus mandates,
 * saved methods and off-session charges, for SEPA Direct Debit and recurring
 * billing. A version 1 provider keeps working everywhere a provider is taken; a
 * block that needs saved methods checks `apiVersion === 2`.
 *
 * `createMandate` returns `invalid_input` for a scheme or account the provider
 * can't take. `chargeSavedMethod` returns a `SavedCharge` whose `failure` holds
 * a decline in the shared vocabulary, and `not_found` for an unknown customer
 * or method. A debit that comes back later arrives as a `payment.reversed`
 * event from `parseWebhook`, with a `reversal`.
 */
export interface PaymentProviderV2 extends Omit<PaymentProvider, "apiVersion"> {
  readonly apiVersion: 2;
  createMandate(
    input: CreateMandateInput,
    options?: PaymentCallOptions,
  ): AsyncResult<Mandate>;
  /** The customer's saved methods, the default one flagged. */
  listPaymentMethods(
    customer: string,
    options?: { readonly signal?: AbortSignal },
  ): AsyncResult<readonly PaymentMethod[]>;
  setDefaultMethod(
    customer: string,
    paymentMethod: string,
    options?: PaymentCallOptions,
  ): AsyncResult<PaymentMethod>;
  /**
   * Charges a saved method without the customer present. The same
   * `idempotencyKey` returns the first call's charge.
   */
  chargeSavedMethod(
    input: ChargeSavedMethodInput,
    options?: PaymentCallOptions,
  ): AsyncResult<SavedCharge>;
}

/** `CreatePaymentInput` for `PaymentProviderV3`, adding Connect fees. */
export interface CreatePaymentInputV3 extends CreatePaymentInput {
  /** Platform application fee in the same currency as `amount` (Connect). */
  readonly applicationFeeAmount?: Money;
}

/** `ChargeSavedMethodInput` for `PaymentProviderV3`, adding Connect fees. */
export interface ChargeSavedMethodInputV3 extends ChargeSavedMethodInput {
  /** Platform application fee in the same currency as `amount` (Connect). */
  readonly applicationFeeAmount?: Money;
}

/** `RefundInput` for `PaymentProviderV3`, adding fee refund control. */
export interface RefundInputV3 extends RefundInput {
  /** Whether to also refund the platform application fee (Connect). */
  readonly refundApplicationFee?: boolean;
}

/** `CreateMandateInput` for `PaymentProviderV3`, adding iDEAL setup. */
export interface CreateMandateInputV3 extends CreateMandateInput {
  /** `"sepa_debit"` (default SetupIntent) or `"ideal"` (save during payment). */
  readonly setupMethod?: MandateSetupMethod;
  /** Initial EUR payment amount when `setupMethod` is `"ideal"`. */
  readonly setupAmount?: Money;
  /** Return URL after bank redirect when `setupMethod` is `"ideal"`. */
  readonly returnUrl?: string;
  /** Order/invoice reference for the initial iDEAL payment. */
  readonly reference?: string;
}

/**
 * `PaymentProvider` at `apiVersion: 3`: everything in version 2 plus connected
 * account scoping (`accountId`), platform application fees, fee refunding and
 * iDEAL-to-SEPA mandate setup (`setupMethod: "ideal"` +
 * `completeMandateSetup`).
 */
export interface PaymentProviderV3 extends Omit<
  PaymentProviderV2,
  | "apiVersion"
  | "createPayment"
  | "refund"
  | "createMandate"
  | "chargeSavedMethod"
> {
  readonly apiVersion: 3;
  /** Bound connected account id (such as Stripe `acct_...`), when scoped. */
  readonly accountId?: string;
  createPayment(
    input: CreatePaymentInputV3,
    options?: PaymentCallOptions,
  ): AsyncResult<Payment>;
  refund(
    paymentId: string,
    input?: RefundInputV3,
    options?: PaymentCallOptions,
  ): AsyncResult<Refund>;
  createMandate(
    input: CreateMandateInputV3,
    options?: PaymentCallOptions,
  ): AsyncResult<Mandate>;
  /**
   * Completes an iDEAL mandate setup after the initial payment succeeded,
   * returning the generated SEPA Direct Debit method and mandate.
   */
  completeMandateSetup?(
    setupPaymentId: string,
    options?: PaymentCallOptions,
  ): AsyncResult<Mandate>;
  chargeSavedMethod(
    input: ChargeSavedMethodInputV3,
    options?: PaymentCallOptions,
  ): AsyncResult<SavedCharge>;
}

/** Any version of the provider interface. */
export type AnyPaymentProvider =
  | PaymentProvider
  | PaymentProviderV2
  | PaymentProviderV3;

/** Whether `provider` takes mandates and saved methods. */
export function supportsSavedMethods(
  provider: AnyPaymentProvider,
): provider is PaymentProviderV2 | PaymentProviderV3 {
  return provider.apiVersion === 2 || provider.apiVersion === 3;
}

/** Whether `provider` supports Connect fees, account scoping and iDEAL mandates. */
export function supportsConnectPayments(
  provider: AnyPaymentProvider,
): provider is PaymentProviderV3 {
  return provider.apiVersion === 3;
}

/**
 * Checks the provider's `apiVersion` (1, 2 or 3) before a block uses it; throws
 * a `TypeError` for anything else.
 */
export function paymentProviderOf<T extends AnyPaymentProvider>(
  provider: T,
): T {
  const version: unknown = provider.apiVersion;

  if (version !== 1 && version !== 2 && version !== 3) {
    throw new TypeError(
      `payments "${provider.name}" targets payment provider API ${String(version)}; this better-supabase supports 1, 2 and 3. Upgrade better-supabase or use a release of the provider for API 1, 2 or 3.`,
    );
  }

  return provider;
}

/** The error for an amount a payment can't carry: not money, or not above zero. */
export function invalidPaymentAmount(amount: unknown): DbError | undefined {
  if (!isMoney(amount)) {
    return dbError(
      "invalid_input",
      "A payment amount is Money: a bigint of minor units and an ISO 4217 currency",
      { hint: "PAYMENT_AMOUNT_INVALID" },
    );
  }

  if (amount.amount <= 0n) {
    return dbError("invalid_input", "A payment amount must be more than zero", {
      hint: "PAYMENT_AMOUNT_INVALID",
    });
  }

  return undefined;
}
