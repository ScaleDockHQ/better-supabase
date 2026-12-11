import type { StripeSource } from "../blocks/stripe.ts";
import type { Result } from "../core/result.ts";
import type { Money } from "./money.ts";
import type {
  Mandate,
  Payment,
  PaymentEvent,
  PaymentEventType,
  PaymentDecline,
  PaymentMethod,
  PaymentProviderV2,
  PaymentReversal,
  PaymentStatus,
  Refund,
  RefundStatus,
  SavedCharge,
} from "./payments.ts";

import { lazyStripe } from "../blocks/stripe.ts";
import { verifyStripeWebhook } from "../blocks/webhooks/verify.ts";
import { dbError } from "../core/errors.ts";
import { err, ok } from "../core/result.ts";
import { temporal } from "../core/temporal-required.ts";
import { invalidPaymentAmount, retryAfter } from "./payments.ts";
import { SEPA_PRE_NOTIFICATION_DAYS } from "./sepa.ts";
import {
  fromStripeAmount,
  idempotency,
  stripeResult,
  toStripeAmount,
} from "./stripe-shared.ts";

type Params = Readonly<Record<string, unknown>>;

type RequestOptions = { readonly idempotencyKey?: string };

/** A PaymentIntent, as far as the adapter reads it. */
export interface StripePaymentIntent {
  readonly id: string;
  readonly status: string;
  readonly amount: number;
  readonly amount_received?: number;
  readonly currency: string;
  readonly client_secret?: string | null;
  readonly metadata?: Readonly<Record<string, string>> | null;
  readonly next_action?: {
    readonly redirect_to_url?: { readonly url?: string | null } | null;
  } | null;
  readonly latest_charge?:
    | string
    | { readonly amount_refunded?: number }
    | null;
  readonly last_payment_error?: StripePaymentError | null;
}

/** The `last_payment_error` of an intent, or the body of a thrown card error. */
export interface StripePaymentError {
  readonly code?: string | null;
  readonly decline_code?: string | null;
  readonly message?: string | null;
}

export interface StripeRefund {
  readonly id: string;
  readonly amount: number;
  readonly currency: string;
  readonly status?: string | null;
  readonly payment_intent?: string | { readonly id: string } | null;
}

/** A SetupIntent, as far as `createMandate` reads it. */
export interface StripeSetupIntent {
  readonly id: string;
  readonly status: string;
  readonly customer?: string | { readonly id: string } | null;
  readonly payment_method?: string | { readonly id: string } | null;
  readonly mandate?: string | { readonly id: string } | null;
  readonly last_setup_error?: { readonly message?: string } | null;
}

/** A SEPA mandate, as far as `createMandate` reads it. */
export interface StripeMandate {
  readonly id: string;
  readonly status: string;
  readonly payment_method?: string | { readonly id: string } | null;
  readonly customer_acceptance?: {
    readonly accepted_at?: number | null;
  } | null;
  readonly payment_method_details?: {
    readonly sepa_debit?: { readonly reference?: string | null } | null;
  } | null;
}

/** A saved payment method, as far as `listPaymentMethods` reads it. */
export interface StripePaymentMethod {
  readonly id: string;
  readonly type: string;
  readonly customer?: string | { readonly id: string } | null;
  readonly card?: {
    readonly brand?: string;
    readonly last4?: string;
    readonly exp_month?: number;
    readonly exp_year?: number;
  } | null;
  readonly sepa_debit?: {
    readonly last4?: string | null;
    readonly country?: string | null;
  } | null;
}

/** A customer, as far as the default method is read. */
export interface StripeCustomer {
  readonly id: string;
  readonly invoice_settings?: {
    readonly default_payment_method?: string | { readonly id: string } | null;
  } | null;
}

/**
 * The part of the Stripe SDK `stripePayments` calls, typed structurally so the
 * block never imports `stripe`.
 */
export interface StripePaymentsClient {
  readonly paymentIntents: {
    create(
      params: {
        readonly amount: number;
        readonly currency: string;
        readonly [key: string]: unknown;
      },
      options?: RequestOptions,
    ): Promise<StripePaymentIntent>;
    retrieve(id: string, params?: Params): Promise<StripePaymentIntent>;
    capture(
      id: string,
      params?: Params,
      options?: RequestOptions,
    ): Promise<StripePaymentIntent>;
    cancel(
      id: string,
      params?: Params,
      options?: RequestOptions,
    ): Promise<StripePaymentIntent>;
  };
  readonly refunds: {
    create(params: Params, options?: RequestOptions): Promise<StripeRefund>;
  };
  readonly setupIntents: {
    create(
      params: Params,
      options?: RequestOptions,
    ): Promise<StripeSetupIntent>;
  };
  readonly mandates: {
    retrieve(id: string, params?: Params): Promise<StripeMandate>;
  };
  readonly paymentMethods: {
    retrieve(id: string, params?: Params): Promise<StripePaymentMethod>;
    list(
      params: Params,
    ): Promise<{ readonly data: readonly StripePaymentMethod[] }>;
  };
  readonly customers: {
    retrieve(id: string, params?: Params): Promise<StripeCustomer>;
    update(
      id: string,
      params: Params,
      options?: RequestOptions,
    ): Promise<StripeCustomer>;
  };
}

export interface StripePaymentsOptions {
  /**
   * A client, a factory such as `stripeFromKey()` from
   * `better-supabase/stripe`, or `{ secretKey }` to create one from `stripe` in
   * plain Node.
   */
  readonly stripe: StripeSource<StripePaymentsClient>;
  /** The endpoint's `whsec_` secret; several while it rotates. */
  readonly webhookSecret: string | readonly string[];
  /** Defaults to `stripe`. */
  readonly name?: string;
  /**
   * Extra PaymentIntent parameters, such as `{ automatic_payment_methods: {
   * enabled: true } }` (the default) or `allowed_payment_method_types`.
   */
  readonly paymentIntent?: Params;
  /** Seconds a webhook timestamp may be off. Defaults to 300. */
  readonly tolerance?: number;
}

const EXPAND = { expand: ["latest_charge"] } as const;

const STATUS: Readonly<Record<string, PaymentStatus>> = {
  requires_payment_method: "requires_action",
  requires_confirmation: "requires_action",
  requires_action: "requires_action",
  processing: "processing",
  requires_capture: "authorized",
  succeeded: "succeeded",
  canceled: "canceled",
};

const REFUND_STATUS: Readonly<Record<string, RefundStatus>> = {
  pending: "pending",
  requires_action: "pending",
  succeeded: "succeeded",
  failed: "failed",
  canceled: "canceled",
};

const EVENTS: Readonly<Record<string, PaymentEventType>> = {
  "payment_intent.requires_action": "payment.requires_action",
  "payment_intent.processing": "payment.processing",
  "payment_intent.amount_capturable_updated": "payment.authorized",
  "payment_intent.succeeded": "payment.succeeded",
  "payment_intent.payment_failed": "payment.failed",
  "payment_intent.canceled": "payment.canceled",
};

const REFERENCE = "better_supabase_reference";

const HARD_DECLINES = new Set([
  "stolen_card",
  "lost_card",
  "pickup_card",
  "fraudulent",
  "restricted_card",
  "invalid_account",
  "card_not_supported",
]);

/**
 * A Stripe payment error as the shared failure: `insufficient_funds` and
 * generic declines can work later; an expired card, a closed account, a revoked
 * mandate, a lost card or a 3-D Secure request can't without the customer.
 */
export function stripeFailure(error: StripePaymentError): PaymentDecline {
  const code = error.decline_code ?? error.code ?? undefined;

  const base = {
    ...(code === undefined ? {} : { code }),
    ...(error.message ? { message: error.message } : {}),
  };

  const known = (
    reason: PaymentDecline["reason"],
    retryable: boolean,
  ): PaymentDecline => ({ reason, ...base, retryable });

  if (code === "insufficient_funds") {
    return known("insufficient_funds", true);
  }

  if (code === "expired_card") {
    return known("expired_method", false);
  }

  if (
    code === "authentication_required" ||
    code === "authentication_not_supported" ||
    code === "payment_intent_authentication_failure"
  ) {
    return known("authentication_required", false);
  }

  if (code === "account_closed" || code === "bank_account_closed") {
    return known("account_closed", false);
  }

  if (
    code === "debit_not_authorized" ||
    code === "mandate_not_found" ||
    code === "payment_method_not_available"
  ) {
    return known("mandate_invalid", false);
  }

  if (
    code === "invalid_account_number" ||
    code === "invalid_iban" ||
    code === "incorrect_number" ||
    code === "invalid_number" ||
    code === "bank_account_unusable"
  ) {
    return known("invalid_account", false);
  }

  if (code === "processing_error" || code === "try_again_later") {
    return known("processing_error", true);
  }

  if (code === undefined) {
    return known("other", false);
  }

  return known("card_declined", !HARD_DECLINES.has(code));
}

/**
 * A Stripe dispute reason as the shared reversal reason: `debit_not_authorized`
 * and `fraudulent` are unauthorized debits (SEPA MD01 and MD06 land here as a
 * refund request).
 */
export function stripeReversal(
  reason: string | undefined,
  message?: string,
): PaymentReversal {
  const code = reason ?? undefined;

  const shared: PaymentReversal["reason"] =
    code === "debit_not_authorized" || code === "fraudulent"
      ? "unauthorized"
      : code === "insufficient_funds"
        ? "insufficient_funds"
        : code === "bank_cannot_process"
          ? "account_closed"
          : code === "customer_initiated"
            ? "refund_requested"
            : code === undefined
              ? "other"
              : "disputed";

  return {
    reason: shared,
    ...(code === undefined ? {} : { code }),
    ...(message === undefined ? {} : { message }),
  };
}

function paymentOf(name: string, intent: StripePaymentIntent): Result<Payment> {
  const charge = intent.latest_charge;

  const refundedAmount =
    typeof charge === "object" && charge !== null
      ? (charge.amount_refunded ?? 0)
      : 0;

  const amount = fromStripeAmount(intent.amount, intent.currency);

  const captured = fromStripeAmount(
    intent.amount_received ?? 0,
    intent.currency,
  );

  const refunded = fromStripeAmount(refundedAmount, intent.currency);

  if (!amount.ok) {
    return amount;
  }

  if (!captured.ok) {
    return captured;
  }

  if (!refunded.ok) {
    return refunded;
  }

  const { [REFERENCE]: reference = "", ...metadata } = intent.metadata ?? {};
  const redirect = intent.next_action?.redirect_to_url?.url;

  return ok({
    id: intent.id,
    provider: name,
    status: STATUS[intent.status] ?? "failed",
    amount: amount.data,
    captured: captured.data,
    refunded: refunded.data,
    reference,
    ...(intent.client_secret ? { clientSecret: intent.client_secret } : {}),
    ...(redirect ? { redirectUrl: redirect } : {}),
    metadata,
  });
}

function refundOf(refund: StripeRefund, paymentId: string): Result<Refund> {
  const amount = fromStripeAmount(refund.amount, refund.currency);

  if (!amount.ok) {
    return amount;
  }

  return ok({
    id: refund.id,
    paymentId,
    amount: amount.data,
    status: REFUND_STATUS[refund.status ?? "pending"] ?? "pending",
  });
}

const isIntent = (value: unknown): value is StripePaymentIntent => {
  const fields = objectOf(value);

  return (
    typeof fields["id"] === "string" &&
    typeof fields["status"] === "string" &&
    typeof fields["amount"] === "number" &&
    typeof fields["currency"] === "string"
  );
};

const objectOf = (value: unknown): Readonly<Record<string, unknown>> =>
  typeof value === "object" && value !== null ? { ...value } : {};

const text = (value: unknown): string | undefined =>
  typeof value === "string" && value.length > 0 ? value : undefined;

/**
 * The payment events in a verified Stripe event, such as one the webhook inbox
 * stored with `stripeInboxVerify`. Event types the contract doesn't cover give
 * none. Needs `Temporal`.
 */
export function stripePaymentEvents(event: unknown): readonly PaymentEvent[] {
  const envelope = objectOf(event);
  const id = text(envelope["id"]);
  const type = text(envelope["type"]);
  const object = objectOf(objectOf(envelope["data"])["object"]);
  const created = envelope["created"];

  if (id === undefined || type === undefined || typeof created !== "number") {
    return [];
  }

  const occurredAt = temporal().Instant.fromEpochMilliseconds(created * 1000);
  const currency = text(object["currency"]);

  const amountOf = (key: string): Money | undefined => {
    const value = object[key];

    if (currency === undefined || typeof value !== "number") {
      return undefined;
    }

    const parsed = fromStripeAmount(value, currency);

    return parsed.ok ? parsed.data : undefined;
  };

  const mapped = EVENTS[type];

  if (mapped !== undefined) {
    const paymentId = text(object["id"]);

    if (paymentId === undefined) {
      return [];
    }

    const reference = text(objectOf(object["metadata"])[REFERENCE]);

    const amount = amountOf(
      mapped === "payment.succeeded" ? "amount_received" : "amount",
    );

    const error = objectOf(object["last_payment_error"]);

    const failure =
      mapped === "payment.failed"
        ? stripeFailure({
            code: text(error["code"]) ?? null,
            decline_code: text(error["decline_code"]) ?? null,
            message: text(error["message"]) ?? null,
          })
        : undefined;

    return [
      {
        id,
        type: mapped,
        paymentId,
        occurredAt,
        ...(reference === undefined ? {} : { reference }),
        ...(amount === undefined ? {} : { amount }),
        ...(failure === undefined ? {} : { failure }),
      },
    ];
  }

  if (type === "charge.dispute.created") {
    const paymentId = text(object["payment_intent"]);

    if (paymentId === undefined) {
      return [];
    }

    const amount = amountOf("amount");

    return [
      {
        id,
        type: "payment.reversed",
        paymentId,
        occurredAt,
        reversal: stripeReversal(text(object["reason"])),
        ...(amount === undefined ? {} : { amount }),
      },
    ];
  }

  if (type.startsWith("refund.")) {
    const status = object["status"];
    const intent = object["payment_intent"];
    const paymentId = text(intent) ?? text(objectOf(intent)["id"]);
    const refundId = text(object["id"]);
    const amount = amountOf("amount");

    if (
      paymentId === undefined ||
      refundId === undefined ||
      (status !== "succeeded" && status !== "failed")
    ) {
      return [];
    }

    return [
      {
        id,
        type: status === "succeeded" ? "refund.succeeded" : "refund.failed",
        paymentId,
        refundId,
        occurredAt,
        ...(amount === undefined ? {} : { amount }),
      },
    ];
  }

  return [];
}

/**
 * A `PaymentProvider` on Stripe PaymentIntents. `stripe` is an optional peer,
 * loaded on first use when `stripe` is `{ secretKey }`; webhooks are verified
 * with WebCrypto, without it.
 */
export function stripePayments(
  options: StripePaymentsOptions,
): PaymentProviderV2 {
  const name = options.name ?? "stripe";
  const client = lazyStripe<StripePaymentsClient>(options.stripe);

  const extra = options.paymentIntent ?? {
    automatic_payment_methods: { enabled: true },
  };

  const sameCurrency = async (
    paymentId: string,
    value: Money | undefined,
  ): Promise<Result<number | undefined>> => {
    if (value === undefined) {
      return ok(undefined);
    }

    const problem = invalidPaymentAmount(value);

    if (problem) {
      return err(problem);
    }

    const intent = await (await client()).paymentIntents.retrieve(paymentId);

    if (intent.currency.toUpperCase() !== value.currency) {
      return err(
        dbError(
          "invalid_input",
          `The payment is in ${intent.currency.toUpperCase()}, not ${value.currency}`,
          { hint: "PAYMENT_CURRENCY_MISMATCH" },
        ),
      );
    }

    return toStripeAmount(value);
  };

  const idOf = (
    value: string | { readonly id: string } | null | undefined,
  ): string | undefined => (typeof value === "string" ? value : value?.id);

  const methodOf = (
    method: StripePaymentMethod,
    customer: string,
    defaultId: string | undefined,
  ): PaymentMethod | undefined => {
    const base = { id: method.id, provider: name, customer };
    const isDefault = method.id === defaultId;

    if (method.type === "card" && method.card) {
      const { brand, last4, exp_month: month, exp_year: year } = method.card;

      return {
        ...base,
        type: "card",
        last4: last4 ?? "",
        isDefault,
        ...(brand === undefined ? {} : { brand }),
        ...(month === undefined || year === undefined
          ? {}
          : { expires: `${year}-${String(month).padStart(2, "0")}` }),
      };
    }

    if (method.type === "sepa_debit" && method.sepa_debit) {
      return {
        ...base,
        type: "sepa_debit",
        last4: method.sepa_debit.last4 ?? "",
        isDefault,
        ...(method.sepa_debit.country
          ? { brand: method.sepa_debit.country }
          : {}),
      };
    }

    return undefined;
  };

  const defaultOf = async (customer: string): Promise<string | undefined> =>
    idOf(
      (await (await client()).customers.retrieve(customer)).invoice_settings
        ?.default_payment_method,
    );

  const failedPayment = (intent: StripePaymentIntent): Result<Payment> => {
    const payment = paymentOf(name, intent);

    return payment.ok ? ok({ ...payment.data, status: "failed" }) : payment;
  };

  return {
    apiVersion: 2,
    name,
    createPayment: (input, call = {}) =>
      stripeResult(async () => {
        const problem = invalidPaymentAmount(input.amount);

        if (problem) {
          return err(problem);
        }

        const amount = toStripeAmount(input.amount);

        if (!amount.ok) {
          return amount;
        }

        const stripe = await client();

        const intent = await stripe.paymentIntents.create(
          {
            ...extra,
            amount: amount.data,
            currency: input.amount.currency.toLowerCase(),
            capture_method: input.capture === "manual" ? "manual" : "automatic",
            metadata: { ...input.metadata, [REFERENCE]: input.reference },
            ...(input.customer === undefined
              ? {}
              : { customer: input.customer }),
            ...(input.description === undefined
              ? {}
              : { description: input.description }),
            ...EXPAND,
          },
          idempotency(call.idempotencyKey),
        );

        return paymentOf(name, intent);
      }),
    capture: (paymentId, input = {}, call = {}) =>
      stripeResult(async () => {
        const amount = await sameCurrency(paymentId, input.amount);

        if (!amount.ok) {
          return amount;
        }

        const intent = await (
          await client()
        ).paymentIntents.capture(
          paymentId,
          {
            ...(amount.data === undefined
              ? {}
              : { amount_to_capture: amount.data }),
            ...EXPAND,
          },
          idempotency(call.idempotencyKey),
        );

        return paymentOf(name, intent);
      }),
    refund: (paymentId, input = {}, call = {}) =>
      stripeResult(async () => {
        const amount = await sameCurrency(paymentId, input.amount);

        if (!amount.ok) {
          return amount;
        }

        const refund = await (
          await client()
        ).refunds.create(
          {
            payment_intent: paymentId,
            ...(amount.data === undefined ? {} : { amount: amount.data }),
            ...(input.reason === undefined
              ? {}
              : { metadata: { reason: input.reason } }),
          },
          idempotency(call.idempotencyKey),
        );

        return refundOf(refund, paymentId);
      }),
    cancel: (paymentId, call = {}) =>
      stripeResult(async () => {
        const intent = await (
          await client()
        ).paymentIntents.cancel(
          paymentId,
          { ...EXPAND },
          idempotency(call.idempotencyKey),
        );

        return paymentOf(name, intent);
      }),
    get: (paymentId) =>
      stripeResult(async () =>
        paymentOf(
          name,
          await (
            await client()
          ).paymentIntents.retrieve(paymentId, { ...EXPAND }),
        ),
      ),
    createMandate: (input, call = {}) =>
      stripeResult(async () => {
        if (input.scheme === "sepa_b2b") {
          return err(
            dbError(
              "invalid_input",
              "Stripe takes SEPA Core mandates only; write B2B debits with sepaDirectDebitXml",
              { hint: "MANDATE_SCHEME_UNSUPPORTED" },
            ),
          );
        }

        if (input.iban === undefined && input.paymentMethod === undefined) {
          return err(
            dbError(
              "invalid_input",
              "A mandate needs an iban or a paymentMethod",
              { hint: "MANDATE_ACCOUNT_REQUIRED" },
            ),
          );
        }

        const acceptedAt = (
          input.acceptance.acceptedAt ?? temporal().Now.instant()
        ).epochMilliseconds;

        const days = input.preNotificationDays ?? SEPA_PRE_NOTIFICATION_DAYS;
        const stripe = await client();

        const setup = await stripe.setupIntents.create(
          {
            customer: input.customer,
            confirm: true,
            usage: "off_session",
            allowed_payment_method_types: ["sepa_debit"],
            ...(input.paymentMethod === undefined
              ? {
                  payment_method_data: {
                    type: "sepa_debit",
                    sepa_debit: { iban: input.iban },
                    billing_details: { name: input.accountHolder },
                  },
                }
              : { payment_method: input.paymentMethod }),
            mandate_data: {
              customer_acceptance: {
                type: "online",
                accepted_at: Math.floor(acceptedAt / 1000),
                online: {
                  ip_address: input.acceptance.ipAddress,
                  user_agent: input.acceptance.userAgent,
                },
              },
            },
            metadata: { pre_notification_days: String(days) },
          },
          idempotency(call.idempotencyKey),
        );

        const mandateId = idOf(setup.mandate);
        const method = idOf(setup.payment_method);

        if (
          (setup.status !== "succeeded" && setup.status !== "processing") ||
          mandateId === undefined ||
          method === undefined
        ) {
          return err(
            dbError(
              "raised",
              setup.last_setup_error?.message ??
                `The mandate was not set up (${setup.status})`,
              { hint: "MANDATE_REFUSED" },
            ),
          );
        }

        const mandate = await stripe.mandates.retrieve(mandateId);

        const signed = temporal()
          .Instant.fromEpochMilliseconds(
            (mandate.customer_acceptance?.accepted_at ??
              Math.floor(acceptedAt / 1000)) * 1000,
          )
          .toZonedDateTimeISO("UTC")
          .toPlainDate();

        const status = mandate.status;

        const result: Mandate = {
          id: mandate.id,
          provider: name,
          scheme: "sepa_core",
          status:
            status === "active" || status === "inactive" ? status : "pending",
          reference:
            mandate.payment_method_details?.sepa_debit?.reference ?? mandate.id,
          customer: input.customer,
          paymentMethodId: idOf(mandate.payment_method) ?? method,
          signedOn: signed,
          sequence: "FRST",
          preNotificationDays: days,
        };

        return ok(result);
      }),
    listPaymentMethods: (customer) =>
      stripeResult(async () => {
        const stripe = await client();
        const defaultId = await defaultOf(customer);
        const methods: PaymentMethod[] = [];

        for (const type of ["card", "sepa_debit"] as const) {
          const listed = await stripe.paymentMethods.list({ customer, type });

          for (const method of listed.data) {
            const mapped = methodOf(method, customer, defaultId);

            if (mapped) {
              methods.push(mapped);
            }
          }
        }

        return ok(methods);
      }),
    setDefaultMethod: (customer, paymentMethod, call = {}) =>
      stripeResult(async () => {
        const stripe = await client();
        const method = await stripe.paymentMethods.retrieve(paymentMethod);

        if (idOf(method.customer) !== customer) {
          return err(
            dbError(
              "invalid_input",
              "The payment method is not saved with this customer",
              { hint: "PAYMENT_METHOD_CUSTOMER_MISMATCH" },
            ),
          );
        }

        await stripe.customers.update(
          customer,
          { invoice_settings: { default_payment_method: paymentMethod } },
          idempotency(call.idempotencyKey),
        );

        const mapped = methodOf(method, customer, paymentMethod);

        return mapped
          ? ok(mapped)
          : err(
              dbError(
                "invalid_input",
                `A ${method.type} method can't be a default here`,
                { hint: "PAYMENT_METHOD_UNSUPPORTED" },
              ),
            );
      }),
    chargeSavedMethod: (input, call = {}) =>
      stripeResult(async () => {
        const problem = invalidPaymentAmount(input.amount);

        if (problem) {
          return err(problem);
        }

        const amount = toStripeAmount(input.amount);

        if (!amount.ok) {
          return amount;
        }

        const method = input.paymentMethod ?? (await defaultOf(input.customer));

        if (method === undefined) {
          return err(
            dbError("not_found", "The customer has no default payment method", {
              hint: "PAYMENT_METHOD_MISSING",
            }),
          );
        }

        const attempt = input.attempt ?? 1;
        const now = input.now ?? temporal().Now.instant();
        const stripe = await client();

        const finish = (
          intent: StripePaymentIntent,
          error: StripePaymentError | null | undefined,
        ): Result<SavedCharge> => {
          if (error === undefined || error === null) {
            const payment = paymentOf(name, intent);

            return payment.ok
              ? ok({ payment: payment.data, attempt })
              : payment;
          }

          const payment = failedPayment(intent);

          if (!payment.ok) {
            return payment;
          }

          const failure = stripeFailure(error);
          const next = retryAfter(failure, attempt, input.retry, now);

          return ok({
            payment: payment.data,
            attempt,
            failure,
            ...(next === undefined ? {} : { nextAttemptAt: next }),
          });
        };

        try {
          const intent = await stripe.paymentIntents.create(
            {
              amount: amount.data,
              currency: input.amount.currency.toLowerCase(),
              customer: input.customer,
              payment_method: method,
              off_session: true,
              confirm: true,
              automatic_payment_methods: {
                enabled: true,
                allow_redirects: "never",
              },
              metadata: { ...input.metadata, [REFERENCE]: input.reference },
              ...(input.description === undefined
                ? {}
                : { description: input.description }),
              ...EXPAND,
            },
            idempotency(call.idempotencyKey),
          );

          return finish(
            intent,
            intent.status === "requires_payment_method" ||
              intent.status === "requires_action" ||
              intent.status === "canceled"
              ? (intent.last_payment_error ?? {
                  code:
                    intent.status === "requires_action"
                      ? "authentication_required"
                      : null,
                })
              : undefined,
          );
        } catch (cause) {
          const fields = objectOf(cause);
          const intent = fields["payment_intent"];

          if (fields["type"] !== "StripeCardError" || !isIntent(intent)) {
            throw cause;
          }

          return finish(intent, {
            code: text(fields["code"]) ?? null,
            decline_code: text(fields["decline_code"]) ?? null,
            message: text(fields["message"]) ?? null,
          });
        }
      }),
    parseWebhook: (input) =>
      stripeResult(async () => {
        const verified = await verifyStripeWebhook(
          input,
          options.webhookSecret,
          options.tolerance === undefined
            ? {}
            : { tolerance: options.tolerance },
        );

        if (!verified.ok) {
          return verified;
        }

        return ok(stripePaymentEvents(verified.data.payload));
      }),
  };
}
