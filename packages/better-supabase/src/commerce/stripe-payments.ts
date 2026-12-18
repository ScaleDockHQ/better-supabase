import type { StripeSource } from "../blocks/stripe.ts";
import type { Result } from "../core/result.ts";
import type { Money } from "./money.ts";
import type {
  Mandate,
  Payment,
  PaymentMethod,
  PaymentProviderV3,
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
  REFERENCE,
  stripeChargeRefundEvents,
  stripeFailure,
  stripePaymentEvents,
  stripeReversal,
} from "./stripe-payments-events.ts";
import {
  fromStripeAmount,
  idempotency,
  stripeResult,
  toStripeAmount,
} from "./stripe-shared.ts";

export {
  stripeChargeRefundEvents,
  stripeFailure,
  stripePaymentEvents,
  stripeReversal,
};

type Params = Readonly<Record<string, unknown>>;

type RequestOptions = {
  readonly idempotencyKey?: string;
  readonly stripeAccount?: string;
};

/** A PaymentIntent, as far as the adapter reads it. */
export interface StripePaymentIntent {
  readonly id: string;
  readonly status: string;
  readonly amount: number;
  readonly amount_received?: number;
  readonly currency: string;
  readonly customer?: string | { readonly id: string } | null;
  readonly client_secret?: string | null;
  readonly metadata?: Readonly<Record<string, string>> | null;
  readonly next_action?: {
    readonly redirect_to_url?: { readonly url?: string | null } | null;
  } | null;
  readonly latest_charge?:
    | string
    | {
        readonly amount_refunded?: number;
        readonly payment_method_details?: {
          readonly ideal?: {
            readonly generated_sepa_debit?:
              | string
              | { readonly id: string }
              | null;
            readonly generated_sepa_debit_mandate?:
              | string
              | { readonly id: string }
              | null;
          } | null;
        } | null;
      }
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
    retrieve(
      id: string,
      params?: Params,
      options?: RequestOptions,
    ): Promise<StripePaymentIntent>;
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
    list?(
      params: Params,
      options?: RequestOptions,
    ): Promise<{
      readonly data: readonly StripeRefund[];
      readonly has_more?: boolean;
    }>;
  };
  readonly setupIntents: {
    create(
      params: Params,
      options?: RequestOptions,
    ): Promise<StripeSetupIntent>;
  };
  readonly mandates: {
    retrieve(
      id: string,
      params?: Params,
      options?: RequestOptions,
    ): Promise<StripeMandate>;
  };
  readonly paymentMethods: {
    retrieve(
      id: string,
      params?: Params,
      options?: RequestOptions,
    ): Promise<StripePaymentMethod>;
    list(
      params: Params,
      options?: RequestOptions,
    ): Promise<{ readonly data: readonly StripePaymentMethod[] }>;
  };
  readonly customers: {
    retrieve(
      id: string,
      params?: Params,
      options?: RequestOptions,
    ): Promise<StripeCustomer>;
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
   * Connected account id (`acct_...`) sent as `stripeAccount` on every Stripe
   * read and write (direct charges on a Connect account).
   */
  readonly stripeAccount?: string;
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
 * A `PaymentProvider` on Stripe PaymentIntents. `stripe` is an optional peer,
 * loaded on first use when `stripe` is `{ secretKey }`; webhooks are verified
 * with WebCrypto, without it.
 */
export function stripePayments(
  options: StripePaymentsOptions,
): PaymentProviderV3 {
  const name = options.name ?? "stripe";
  const accountId = options.stripeAccount;
  const client = lazyStripe<StripePaymentsClient>(options.stripe);

  const reqOptions = (idempotencyKey?: string): RequestOptions | undefined => {
    const base = idempotency(idempotencyKey);

    if (accountId === undefined) {
      return base;
    }

    return { ...base, stripeAccount: accountId };
  };

  const feeAmountOf = (
    fee: Money | undefined,
    amount: Money,
  ): Result<number | undefined> => {
    if (fee === undefined) {
      return ok(undefined);
    }

    if (fee.currency !== amount.currency) {
      return err(
        dbError(
          "invalid_input",
          `Application fee currency ${fee.currency} does not match payment currency ${amount.currency}`,
          { hint: "PAYMENT_CURRENCY_MISMATCH" },
        ),
      );
    }

    if (fee.amount < 0n || fee.amount > amount.amount) {
      return err(
        dbError(
          "invalid_input",
          "Application fee must be between 0 and the payment amount",
          { hint: "PAYMENT_FEE_INVALID" },
        ),
      );
    }

    return fee.amount === 0n ? ok(0) : toStripeAmount(fee);
  };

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

    const intent = await (
      await client()
    ).paymentIntents.retrieve(paymentId, undefined, reqOptions());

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
      (
        await (
          await client()
        ).customers.retrieve(customer, undefined, reqOptions())
      ).invoice_settings?.default_payment_method,
    );

  const failedPayment = (intent: StripePaymentIntent): Result<Payment> => {
    const payment = paymentOf(name, intent);

    return payment.ok ? ok({ ...payment.data, status: "failed" }) : payment;
  };

  return {
    apiVersion: 3,
    name,
    ...(accountId === undefined ? {} : { accountId }),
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

        const fee = feeAmountOf(input.applicationFeeAmount, input.amount);

        if (!fee.ok) {
          return fee;
        }

        const stripe = await client();

        const intent = await stripe.paymentIntents.create(
          {
            ...extra,
            amount: amount.data,
            currency: input.amount.currency.toLowerCase(),
            capture_method: input.capture === "manual" ? "manual" : "automatic",
            metadata: { ...input.metadata, [REFERENCE]: input.reference },
            ...(fee.data === undefined
              ? {}
              : { application_fee_amount: fee.data }),
            ...(input.customer === undefined
              ? {}
              : { customer: input.customer }),
            ...(input.description === undefined
              ? {}
              : { description: input.description }),
            ...EXPAND,
          },
          reqOptions(call.idempotencyKey),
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
          reqOptions(call.idempotencyKey),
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
            ...(input.refundApplicationFee === undefined
              ? {}
              : { refund_application_fee: input.refundApplicationFee }),
            ...(input.reason === undefined
              ? {}
              : { metadata: { reason: input.reason } }),
          },
          reqOptions(call.idempotencyKey),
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
          reqOptions(call.idempotencyKey),
        );

        return paymentOf(name, intent);
      }),
    get: (paymentId) =>
      stripeResult(async () =>
        paymentOf(
          name,
          await (
            await client()
          ).paymentIntents.retrieve(paymentId, { ...EXPAND }, reqOptions()),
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

        const acceptedAt = (
          input.acceptance.acceptedAt ?? temporal().Now.instant()
        ).epochMilliseconds;

        const days = input.preNotificationDays ?? SEPA_PRE_NOTIFICATION_DAYS;
        const stripe = await client();

        if (input.setupMethod === "ideal") {
          if (input.setupAmount === undefined) {
            return err(
              dbError(
                "invalid_input",
                "An iDEAL mandate setup needs a positive EUR setupAmount",
                { hint: "MANDATE_AMOUNT_REQUIRED" },
              ),
            );
          }

          const problem = invalidPaymentAmount(input.setupAmount);

          if (problem) {
            return err(problem);
          }

          if (input.setupAmount.currency !== "EUR") {
            return err(
              dbError(
                "invalid_input",
                "iDEAL mandate setup only supports EUR",
                { hint: "PAYMENT_CURRENCY_MISMATCH" },
              ),
            );
          }

          const amount = toStripeAmount(input.setupAmount);

          if (!amount.ok) {
            return amount;
          }

          const intent = await stripe.paymentIntents.create(
            {
              amount: amount.data,
              currency: "eur",
              customer: input.customer,
              setup_future_usage: "off_session",
              allowed_payment_method_types: ["ideal"],
              ...(input.returnUrl === undefined
                ? {}
                : { return_url: input.returnUrl }),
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
              metadata: {
                pre_notification_days: String(days),
                ...(input.reference === undefined
                  ? {}
                  : { [REFERENCE]: input.reference }),
              },
              ...EXPAND,
            },
            reqOptions(call.idempotencyKey),
          );

          const signed = temporal()
            .Instant.fromEpochMilliseconds(acceptedAt)
            .toZonedDateTimeISO("UTC")
            .toPlainDate();

          const redirectUrl =
            intent.next_action?.redirect_to_url?.url ?? undefined;

          return ok({
            id: intent.id,
            provider: name,
            scheme: "sepa_core",
            status: "pending",
            reference: intent.id,
            customer: input.customer,
            paymentMethodId: "",
            signedOn: signed,
            sequence: "FRST",
            preNotificationDays: days,
            setupPaymentId: intent.id,
            ...(intent.client_secret
              ? { clientSecret: intent.client_secret }
              : {}),
            ...(redirectUrl === undefined ? {} : { redirectUrl }),
          });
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
          reqOptions(call.idempotencyKey),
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

        const mandate = await stripe.mandates.retrieve(
          mandateId,
          undefined,
          reqOptions(),
        );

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
    completeMandateSetup: (setupPaymentId) =>
      stripeResult(async () => {
        const stripe = await client();

        const intent = await stripe.paymentIntents.retrieve(
          setupPaymentId,
          { ...EXPAND },
          reqOptions(),
        );

        if (intent.status !== "succeeded") {
          return err(
            dbError(
              "raised",
              `The iDEAL setup payment has not succeeded yet (${intent.status})`,
              { hint: "MANDATE_SETUP_INCOMPLETE" },
            ),
          );
        }

        const charge =
          typeof intent.latest_charge === "object" &&
          intent.latest_charge !== null
            ? intent.latest_charge
            : undefined;

        const ideal = charge?.payment_method_details?.ideal;
        const methodId = idOf(ideal?.generated_sepa_debit);
        const mandateId = idOf(ideal?.generated_sepa_debit_mandate);
        const customerId = idOf(intent.customer);

        if (
          methodId === undefined ||
          mandateId === undefined ||
          customerId === undefined
        ) {
          return err(
            dbError(
              "raised",
              "The succeeded iDEAL payment did not generate a SEPA Direct Debit method and mandate",
              { hint: "MANDATE_NOT_GENERATED" },
            ),
          );
        }

        const mandate = await stripe.mandates.retrieve(
          mandateId,
          undefined,
          reqOptions(),
        );

        const signed = temporal()
          .Instant.fromEpochMilliseconds(
            (mandate.customer_acceptance?.accepted_at ??
              Math.floor(Date.now() / 1000)) * 1000,
          )
          .toZonedDateTimeISO("UTC")
          .toPlainDate();

        const rawDays = Number(intent.metadata?.["pre_notification_days"]);

        const days =
          Number.isInteger(rawDays) && rawDays > 0
            ? rawDays
            : SEPA_PRE_NOTIFICATION_DAYS;

        const status = mandate.status;

        return ok({
          id: mandate.id,
          provider: name,
          scheme: "sepa_core",
          status:
            status === "active" || status === "inactive" ? status : "pending",
          reference:
            mandate.payment_method_details?.sepa_debit?.reference ?? mandate.id,
          customer: customerId,
          paymentMethodId: methodId,
          signedOn: signed,
          sequence: "RCUR",
          preNotificationDays: days,
          setupPaymentId: intent.id,
        });
      }),
    listPaymentMethods: (customer) =>
      stripeResult(async () => {
        const stripe = await client();
        const defaultId = await defaultOf(customer);
        const methods: PaymentMethod[] = [];

        for (const type of ["card", "sepa_debit"] as const) {
          const listed = await stripe.paymentMethods.list(
            { customer, type },
            reqOptions(),
          );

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

        const method = await stripe.paymentMethods.retrieve(
          paymentMethod,
          undefined,
          reqOptions(),
        );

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
          reqOptions(call.idempotencyKey),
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

        const fee = feeAmountOf(input.applicationFeeAmount, input.amount);

        if (!fee.ok) {
          return fee;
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
              ...(fee.data === undefined
                ? {}
                : { application_fee_amount: fee.data }),
              ...(input.description === undefined
                ? {}
                : { description: input.description }),
              ...EXPAND,
            },
            reqOptions(call.idempotencyKey),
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
