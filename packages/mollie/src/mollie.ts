import type { AsyncResult, Result } from "better-supabase";
import type {
  CreatePaymentInput,
  Payment,
  PaymentCallOptions,
  PaymentMethod,
  PaymentProvider,
  SavedCharge,
} from "better-supabase/commerce";

import { AsyncResult as Async, dbError, err, ok } from "better-supabase";
import { invalidPaymentAmount, retryAfter } from "better-supabase/commerce";

import type { MollieClientOptions } from "./api.ts";
import type { Json } from "./read.ts";

import { mollieClient } from "./api.ts";
import {
  DEFAULT_MANDATE,
  failureOf,
  mandateOf,
  methodOf,
  molliePaymentEvents,
  paymentOf,
  refundOf,
  REFERENCE,
} from "./map.ts";
import { list, mollieAmount, obj, str } from "./read.ts";

export interface MolliePaymentsOptions extends MollieClientOptions {
  /** Defaults to `mollie`. */
  readonly name?: string;
  /**
   * Where Mollie posts `id=tr_...` when a payment changes. It must be public
   * and unguessable: put a secret in the path, since Mollie signs nothing.
   */
  readonly webhookUrl?: string;
  /**
   * Methods a checkout offers, such as `["ideal", "bancontact", "creditcard"]`.
   * Leave it out to show every method enabled on the profile. `wero` is a
   * method id in Mollie's API.
   */
  readonly method?: string | readonly string[];
  /** A Mollie locale such as `nl_NL`. */
  readonly locale?: string;
  /**
   * Temporal for runtimes without one (`import { Temporal } from
   * "temporal-polyfill"`).
   */
  readonly temporal?: typeof Temporal;
}

export interface MollieCreatePaymentInput extends CreatePaymentInput {
  /** Overrides the adapter's `method` for this payment. */
  readonly method?: string | readonly string[];
}

/** `PaymentProvider` plus the first payment that creates a SEPA mandate. */
export interface MolliePaymentProvider extends PaymentProvider {
  createPayment(
    input: MollieCreatePaymentInput,
    options?: PaymentCallOptions,
  ): AsyncResult<Payment>;
  /**
   * A payment with `sequenceType: "first"`. When the customer pays with iDEAL,
   * Bancontact, a card or similar, Mollie saves a mandate that
   * `chargeSavedMethod` later charges with `sequenceType: "recurring"`.
   * Requires `customer`.
   */
  get(
    paymentId: string,
    options?: { readonly signal?: AbortSignal },
  ): AsyncResult<Payment>;
  cancel(paymentId: string, options?: PaymentCallOptions): AsyncResult<Payment>;
  createFirstPayment(
    input: MollieCreatePaymentInput,
    options?: PaymentCallOptions,
  ): AsyncResult<Payment>;
}

function runtimeTemporal(
  provided: typeof Temporal | undefined,
): typeof Temporal | undefined {
  return provided ?? globalThis.Temporal;
}

const ID = /^[A-Za-z0-9_-]+$/;

const badId = (kind: string) =>
  dbError("invalid_input", `Not a Mollie ${kind} id`, {
    hint: "MOLLIE_ID_INVALID",
  });

const call = (options: PaymentCallOptions | undefined) => ({
  idempotencyKey: options?.idempotencyKey,
  signal: options?.signal,
});

/**
 * A `PaymentProvider` (API 3) on the Mollie Payments API v2: iDEAL, Wero,
 * Bancontact, cards and SEPA Direct Debit, refunds, mandates and recurring
 * charges. Mollie webhooks carry only an id, so `parseWebhook` fetches the
 * payment and maps its status.
 */
export function molliePayments(
  options: MolliePaymentsOptions,
): MolliePaymentProvider {
  const name = options.name ?? "mollie";
  const client = mollieClient(options);

  const temporalOf = (): typeof Temporal => {
    const namespace = runtimeTemporal(options.temporal);

    if (namespace === undefined) {
      throw new TypeError(
        "Temporal is not available; pass molliePayments({ temporal }) from temporal-polyfill",
      );
    }

    return namespace;
  };

  const fetchPayment = async (
    id: string,
    signal?: AbortSignal,
  ): Promise<Result<Json>> => {
    if (!ID.test(id)) {
      return err(badId("payment"));
    }

    return client.get(`/payments/${id}`, {
      query: { embed: "refunds,chargebacks" },
      signal,
    });
  };

  const paymentResult = (json: Result<Json>): Result<Payment> =>
    json.ok ? paymentOf(name, json.data) : json;

  const body = (
    input: MollieCreatePaymentInput,
    extra: Readonly<Record<string, unknown>>,
  ): Result<Record<string, unknown>> => {
    const problem = invalidPaymentAmount(input.amount);

    if (problem) {
      return err(problem);
    }

    if (input.applicationFeeAmount !== undefined) {
      return err(
        dbError(
          "invalid_input",
          "Mollie does not support platform application fees (applicationFeeAmount)",
          { hint: "PAYMENT_APPLICATION_FEE_UNSUPPORTED" },
        ),
      );
    }

    const method = input.method ?? options.method;

    return ok({
      amount: mollieAmount(input.amount),
      description: (input.description ?? input.reference).slice(0, 255),
      metadata: { ...input.metadata, [REFERENCE]: input.reference },
      ...(input.returnUrl === undefined
        ? {}
        : { redirectUrl: input.returnUrl }),
      ...(options.webhookUrl === undefined
        ? {}
        : { webhookUrl: options.webhookUrl }),
      ...(method === undefined ? {} : { method }),
      ...(options.locale === undefined ? {} : { locale: options.locale }),
      ...(input.capture === "manual" ? { captureMode: "manual" } : {}),
      ...(input.customer === undefined ? {} : { customerId: input.customer }),
      ...extra,
    });
  };

  const create = (
    input: MollieCreatePaymentInput,
    options_: PaymentCallOptions | undefined,
    sequence: "oneoff" | "first",
  ): AsyncResult<Payment> =>
    Async.from(async () => {
      if (input.returnUrl === undefined) {
        return err(
          dbError("invalid_input", "A Mollie payment needs a returnUrl", {
            hint: "PAYMENT_RETURN_URL_REQUIRED",
          }),
        );
      }

      if (sequence === "first" && input.customer === undefined) {
        return err(
          dbError("invalid_input", "A first payment needs a customer", {
            hint: "PAYMENT_CUSTOMER_REQUIRED",
          }),
        );
      }

      const payload = body(input, { sequenceType: sequence });

      if (!payload.ok) {
        return payload;
      }

      return paymentResult(
        await client.post("/payments", {
          body: payload.data,
          ...call(options_),
        }),
      );
    });

  const mandates = async (
    customer: string,
    signal?: AbortSignal,
  ): Promise<Result<readonly Json[]>> => {
    if (!ID.test(customer)) {
      return err(badId("customer"));
    }

    const found = await client.get(`/customers/${customer}/mandates`, {
      signal,
    });

    return found.ok
      ? ok(list(obj(found.data["_embedded"])["mandates"]))
      : found;
  };

  const defaultOf = async (
    customer: string,
    all: readonly Json[],
  ): Promise<string | undefined> => {
    const found = await client.get(`/customers/${customer}`);

    const saved = found.ok
      ? str(obj(found.data["metadata"])[DEFAULT_MANDATE])
      : undefined;

    const valid = all.filter((mandate) => mandate["status"] === "valid");

    return valid.some((mandate) => mandate["id"] === saved)
      ? saved
      : str(valid[0]?.["id"]);
  };

  return {
    apiVersion: 3,
    name,
    createPayment: (input, options_) => create(input, options_, "oneoff"),
    createFirstPayment: (input, options_) => create(input, options_, "first"),
    capture: (paymentId, input = {}, options_) =>
      Async.from(async () => {
        const current = await fetchPayment(paymentId, options_?.signal);

        if (!current.ok) {
          return current;
        }

        const payment = paymentOf(name, current.data);

        if (!payment.ok) {
          return payment;
        }

        const value = input.amount ?? payment.data.amount;

        if (value.currency !== payment.data.amount.currency) {
          return err(
            dbError(
              "invalid_input",
              `The payment is in ${payment.data.amount.currency}, not ${value.currency}`,
              { hint: "PAYMENT_CURRENCY_MISMATCH" },
            ),
          );
        }

        const problem = invalidPaymentAmount(value);

        if (problem) {
          return err(problem);
        }

        const captured = await client.post(`/payments/${paymentId}/captures`, {
          body: { amount: mollieAmount(value) },
          ...call(options_),
        });

        if (!captured.ok) {
          return captured;
        }

        return paymentResult(await fetchPayment(paymentId, options_?.signal));
      }),
    refund: (paymentId, input = {}, options_) =>
      Async.from(async () => {
        if (input.refundApplicationFee !== undefined) {
          return err(
            dbError(
              "invalid_input",
              "Mollie does not support refundApplicationFee",
              { hint: "PAYMENT_APPLICATION_FEE_UNSUPPORTED" },
            ),
          );
        }

        const current = await fetchPayment(paymentId, options_?.signal);

        if (!current.ok) {
          return current;
        }

        const payment = paymentOf(name, current.data);

        if (!payment.ok) {
          return payment;
        }

        const left =
          payment.data.captured.amount - payment.data.refunded.amount;

        const amount = input.amount ?? {
          amount: left,
          currency: payment.data.amount.currency,
        };

        if (amount.currency !== payment.data.amount.currency) {
          return err(
            dbError(
              "invalid_input",
              `The payment is in ${payment.data.amount.currency}, not ${amount.currency}`,
              { hint: "PAYMENT_CURRENCY_MISMATCH" },
            ),
          );
        }

        const problem = invalidPaymentAmount(amount);

        if (problem) {
          return err(problem);
        }

        if (amount.amount > left) {
          return err(
            dbError("invalid_input", "The refund is more than what is left", {
              hint: "REFUND_EXCEEDS_CAPTURED",
            }),
          );
        }

        const refund = await client.post(`/payments/${paymentId}/refunds`, {
          body: {
            amount: mollieAmount(amount),
            ...(input.reason === undefined
              ? {}
              : { description: input.reason.slice(0, 255) }),
          },
          ...call(options_),
        });

        return refund.ok ? refundOf(refund.data, paymentId) : refund;
      }),
    cancel: (paymentId, options_) =>
      Async.from(async () => {
        if (!ID.test(paymentId)) {
          return err(badId("payment"));
        }

        return paymentResult(
          await client.delete(`/payments/${paymentId}`, call(options_)),
        );
      }),
    get: (paymentId, options_) =>
      Async.from(async () =>
        paymentResult(await fetchPayment(paymentId, options_?.signal)),
      ),
    createMandate: (input, options_) =>
      Async.from(async () => {
        if (input.setupMethod === "ideal") {
          return err(
            dbError(
              "invalid_input",
              "Mollie does not support setupMethod 'ideal' in createMandate; use createFirstPayment",
              { hint: "MANDATE_SETUP_METHOD_UNSUPPORTED" },
            ),
          );
        }

        if (input.scheme === "sepa_b2b") {
          return err(
            dbError(
              "invalid_input",
              "Mollie takes SEPA Core mandates only; write B2B debits with sepaDirectDebitXml",
              { hint: "MANDATE_SCHEME_UNSUPPORTED" },
            ),
          );
        }

        if (input.iban === undefined) {
          return err(
            dbError(
              "invalid_input",
              "A Mollie mandate needs an iban; for a saved card or iDEAL use createFirstPayment",
              { hint: "MANDATE_ACCOUNT_REQUIRED" },
            ),
          );
        }

        if (!ID.test(input.customer)) {
          return err(badId("customer"));
        }

        const temporal = temporalOf();

        const signed = (input.acceptance.acceptedAt ?? temporal.Now.instant())
          .toZonedDateTimeISO("UTC")
          .toPlainDate();

        const created = await client.post(
          `/customers/${input.customer}/mandates`,
          {
            body: {
              method: "directdebit",
              consumerName: input.accountHolder,
              consumerAccount: input.iban.replaceAll(" ", ""),
              signatureDate: signed.toString(),
            },
            ...call(options_),
          },
        );

        if (!created.ok) {
          return created;
        }

        return ok(
          mandateOf(
            name,
            created.data,
            input.customer,
            input.preNotificationDays,
            temporal,
          ),
        );
      }),
    listPaymentMethods: (customer, options_) =>
      Async.from(async () => {
        const all = await mandates(customer, options_?.signal);

        if (!all.ok) {
          return all;
        }

        const defaultId = await defaultOf(customer, all.data);
        const methods: PaymentMethod[] = [];

        for (const mandate of all.data) {
          const mapped = methodOf(name, mandate, customer, defaultId);

          if (mapped) {
            methods.push(mapped);
          }
        }

        return ok(methods);
      }),
    setDefaultMethod: (customer, paymentMethod, options_) =>
      Async.from(async () => {
        const all = await mandates(customer);

        if (!all.ok) {
          return all;
        }

        const mandate = all.data.find((item) => item["id"] === paymentMethod);

        const mapped = mandate
          ? methodOf(name, mandate, customer, paymentMethod)
          : undefined;

        if (!mapped) {
          return err(
            dbError(
              "invalid_input",
              "The payment method is not saved with this customer",
              { hint: "PAYMENT_METHOD_CUSTOMER_MISMATCH" },
            ),
          );
        }

        const found = await client.get(`/customers/${customer}`);

        if (!found.ok) {
          return found;
        }

        // Mollie replaces customer metadata as a whole, so keep what is there.
        const updated = await client.patch(`/customers/${customer}`, {
          body: {
            metadata: {
              ...obj(found.data["metadata"]),
              [DEFAULT_MANDATE]: paymentMethod,
            },
          },
          ...call(options_),
        });

        return updated.ok ? ok(mapped) : updated;
      }),
    chargeSavedMethod: (input, options_) =>
      Async.from(async (): Promise<Result<SavedCharge>> => {
        const payload = body(
          {
            amount: input.amount,
            reference: input.reference,
            customer: input.customer,
            ...(input.applicationFeeAmount === undefined
              ? {}
              : { applicationFeeAmount: input.applicationFeeAmount }),
            ...(input.description === undefined
              ? {}
              : { description: input.description }),
            ...(input.metadata === undefined
              ? {}
              : { metadata: input.metadata }),
          },
          { sequenceType: "recurring" },
        );

        if (!payload.ok) {
          return payload;
        }

        const all = await mandates(input.customer, options_?.signal);

        if (!all.ok) {
          return all;
        }

        const mandateId =
          input.paymentMethod ?? (await defaultOf(input.customer, all.data));

        if (mandateId === undefined) {
          return err(
            dbError("not_found", "The customer has no valid mandate", {
              hint: "PAYMENT_METHOD_MISSING",
            }),
          );
        }

        const attempt = input.attempt ?? 1;
        const now = input.now ?? temporalOf().Now.instant();

        const created = await client.post("/payments", {
          body: { ...payload.data, mandateId },
          ...call(options_),
        });

        if (!created.ok) {
          return created;
        }

        const payment = paymentOf(name, created.data);

        if (!payment.ok) {
          return payment;
        }

        if (payment.data.status !== "failed") {
          return ok({ payment: payment.data, attempt });
        }

        const failure = failureOf(created.data);
        const next = retryAfter(failure, attempt, input.retry, now);

        return ok({
          payment: payment.data,
          attempt,
          failure,
          ...(next === undefined ? {} : { nextAttemptAt: next }),
        });
      }),
    parseWebhook: (input) =>
      Async.from(async () => {
        const text = input instanceof Request ? await input.text() : input.body;
        const id = new URLSearchParams(text).get("id");

        if (id === null || !ID.test(id)) {
          return err(
            dbError("invalid_input", "The webhook body has no payment id", {
              hint: "MOLLIE_WEBHOOK_INVALID",
            }),
          );
        }

        const payment = await fetchPayment(id);

        if (!payment.ok) {
          // Mollie asks for a 200 for ids it does not know, so there is nothing to do.
          return payment.error.kind === "not_found" ? ok([]) : payment;
        }

        return ok(molliePaymentEvents(payment.data, temporalOf()));
      }),
  };
}
