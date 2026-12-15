import type { Money } from "../../commerce/money.ts";
import type {
  AnyPaymentProvider,
  Payment as ProviderPayment,
  PaymentEvent,
} from "../../commerce/payments.ts";
import type {
  BlockFields,
  ExtraFields,
  FieldsOf,
} from "../../core/block-fields.ts";
import type {
  BlockTemporalOptions,
  Count,
  FacetResult,
  ListPage,
  PageOptions,
} from "../../core/block-helpers.ts";
import type { BlockHooks } from "../../core/block-hooks.ts";
import type { BlockTenantOptions } from "../../core/block-tenant.ts";
import type { BlockTransport } from "../../core/block-transport.ts";
import type { CountOptions, FacetOptions } from "../../core/entity-list.ts";
import type { DbError, ErrorMapper } from "../../core/errors.ts";
import type { Logger } from "../../core/logger.ts";
import type { Result } from "../../core/result.ts";
import type { WebhookInput } from "../../core/signatures.ts";
import type { StandardSchemaV1 } from "../../core/standard.ts";
import type { RecordRef } from "../../schema/types.ts";
import type { MandateRetryPolicy, PaymentMandates } from "./mandates.ts";

import {
  invalidPaymentAmount,
  paymentProviderOf,
} from "../../commerce/payments.ts";
import { blockFields } from "../../core/block-fields.ts";
import { withBlockHooks } from "../../core/block-hooks.ts";
import { requireTenant } from "../../core/block-tenant.ts";
import { entityList } from "../../core/entity-list.ts";
import { dbError } from "../../core/errors.ts";
import { isRecord } from "../../core/guards.ts";
import { AsyncResult, err, ok } from "../../core/result.ts";
import { amountText, moneyOf } from "../money-codec.ts";
import {
  applyTemporal,
  blockCall,
  optionalText,
  recordOf,
  recordsOf,
  requiredInstant,
  textOf,
} from "../shared.ts";
import { paymentListSurface } from "./lists.ts";
import { mandateMethods } from "./mandates.ts";
import { stripePaymentsEvents } from "./stripe.ts";

export type PaymentStatus =
  | "requires_action"
  | "processing"
  | "authorized"
  | "succeeded"
  | "failed"
  | "cancelled";

export type PaymentRefundStatus =
  | "pending"
  | "succeeded"
  | "failed"
  | "cancelled";

export type PaymentDisputeStatus =
  | "needs_response"
  | "under_review"
  | "won"
  | "lost";

export type PaymentAccountStatus =
  | "pending"
  | "active"
  | "restricted"
  | "disabled";

/** A tenant's account with a payment provider, such as a Stripe Connect account. */
export interface PaymentAccount {
  readonly id: string;
  readonly organizationId: string;
  readonly provider: string;
  /** The provider's account id, such as `acct_123`. Never a key. */
  readonly reference: string;
  readonly status: PaymentAccountStatus;
  readonly capabilities: Readonly<Record<string, unknown>>;
  /** The account payments of this provider use when they name none. */
  readonly isDefault: boolean;
  /** A key in the credentials block, for a tenant that brings its own. */
  readonly credentialRef?: string;
  readonly createdAt: Temporal.Instant;
  readonly updatedAt: Temporal.Instant;
}

export interface PaymentAccountInput {
  readonly provider: string;
  readonly reference: string;
  /** Default `pending`. */
  readonly status?: PaymentAccountStatus;
  readonly capabilities?: Readonly<Record<string, unknown>>;
  /** Default: true for the tenant's first account of the provider. */
  readonly isDefault?: boolean;
  readonly credentialRef?: string;
}

/** A payment for a payable record, mirroring the provider's payment. */
export interface Payment<F extends object = Record<never, never>> {
  readonly id: string;
  readonly organizationId: string;
  /** The invoice, order, booking or other record this pays. */
  readonly payable: RecordRef;
  readonly accountId?: string;
  /** The provider account's id, such as the Stripe Connect `acct_` id. */
  readonly accountReference?: string;
  readonly provider: string;
  /** The provider's payment id, once the provider made the payment. */
  readonly reference?: string;
  readonly idempotencyKey: string;
  readonly amount: Money;
  readonly captured: Money;
  readonly refunded: Money;
  readonly status: PaymentStatus;
  readonly captureMethod: "automatic" | "manual";
  readonly customer?: string;
  readonly failureCode?: string;
  readonly failureReason?: string;
  readonly description?: string;
  readonly metadata: Readonly<Record<string, unknown>>;
  /** When the payable's block recorded the payment. */
  readonly settledAt?: Temporal.Instant;
  readonly createdBy?: string;
  readonly createdAt: Temporal.Instant;
  readonly updatedAt: Temporal.Instant;
  /** The extra columns, keyed by database name. */
  readonly fields: ExtraFields<F>;
}

export interface PayInput<F extends object = Record<never, never>> {
  /** The record this pays: `{ type: "invoice", id }`, an order or a booking. */
  readonly payable: RecordRef;
  readonly amount: Money;
  /**
   * The same key returns the payment it made first, at the provider too, so a
   * retried request never charges twice.
   */
  readonly idempotencyKey: string;
  /** Default: the tenant's default account of the provider, else none. */
  readonly accountId?: string;
  /** `manual` holds the funds until `capture`. Default `automatic`. */
  readonly capture?: "automatic" | "manual";
  /** The provider's customer id. */
  readonly customer?: string;
  readonly description?: string;
  readonly returnUrl?: string;
  readonly metadata?: Readonly<Record<string, string>>;
  /** The extra columns to set. */
  readonly fields?: Partial<F>;
}

export interface PayOutcome<F extends object = Record<never, never>> {
  readonly payment: Payment<F>;
  /**
   * The secret the paying browser confirms with (Stripe's `client_secret`).
   * Never stored; hand it to the payer only.
   */
  readonly clientSecret?: string;
  readonly redirectUrl?: string;
}

export interface PaymentRefund {
  readonly id: string;
  readonly organizationId: string;
  readonly paymentId: string;
  readonly reference?: string;
  readonly idempotencyKey: string;
  readonly amount: Money;
  readonly status: PaymentRefundStatus;
  readonly reason?: string;
  readonly settledAt?: Temporal.Instant;
  readonly createdAt: Temporal.Instant;
  readonly updatedAt: Temporal.Instant;
}

export interface RefundPaymentInput {
  readonly paymentId: string;
  /** Default: what is left to refund. */
  readonly amount?: Money;
  readonly reason?: string;
  /** The same key returns the refund it made first. */
  readonly idempotencyKey?: string;
}

export interface PaymentDispute {
  readonly id: string;
  readonly organizationId: string;
  readonly paymentId: string;
  readonly reference: string;
  readonly amount: Money;
  readonly status: PaymentDisputeStatus;
  readonly reason?: string;
  readonly evidenceDueAt?: Temporal.Instant;
  readonly closedAt?: Temporal.Instant;
  readonly createdAt: Temporal.Instant;
  readonly updatedAt: Temporal.Instant;
}

/** A method saved with the provider: references and display fields only. */
export interface SavedPaymentMethod {
  readonly id: string;
  readonly organizationId: string;
  readonly payer: RecordRef;
  readonly provider: string;
  readonly customer?: string;
  /** The provider's method id, such as `pm_123`. */
  readonly reference: string;
  /** `card`, `sepa_debit` or another provider type. */
  readonly type: string;
  readonly brand?: string;
  readonly last4?: string;
  /** `YYYY-MM`. */
  readonly expires?: string;
  readonly mandateReference?: string;
  readonly mandateStatus?: "pending" | "active" | "inactive";
  readonly isDefault: boolean;
  readonly createdAt: Temporal.Instant;
  readonly updatedAt: Temporal.Instant;
}

export interface SavePaymentMethodInput {
  readonly payer: RecordRef;
  /** Default: the `provider` option's name. */
  readonly provider?: string;
  readonly reference: string;
  readonly type: string;
  readonly customer?: string;
  readonly brand?: string;
  readonly last4?: string;
  readonly expires?: string;
  readonly mandateReference?: string;
  readonly mandateStatus?: "pending" | "active" | "inactive";
  readonly isDefault?: boolean;
}

/**
 * A provider webhook event in the shape `applyEvent` takes: a payment or refund
 * event from the shared provider contract, a dispute, or an account update.
 * `stripePaymentsEvents` reads them from a Stripe event.
 */
export type PaymentsWebhookEvent =
  | { readonly kind: "payment"; readonly event: PaymentEvent }
  | {
      readonly kind: "dispute";
      /** The provider's event id. */
      readonly id: string;
      readonly type: "dispute.created" | "dispute.updated" | "dispute.closed";
      /** The provider's payment id. */
      readonly paymentId: string;
      readonly disputeId: string;
      readonly status: PaymentDisputeStatus;
      readonly reason?: string;
      readonly amount?: Money;
      readonly evidenceDueAt?: Temporal.Instant;
    }
  | {
      readonly kind: "account";
      readonly id: string;
      /** The provider's account id. */
      readonly accountId: string;
      readonly status: PaymentAccountStatus;
      readonly capabilities?: Readonly<Record<string, unknown>>;
    };

/** What `applyEvent` did with one event. */
export interface PaymentEventOutcome {
  readonly eventId: string;
  readonly type: string;
  /** `duplicate`: the event id was applied before, so nothing changed. */
  readonly outcome: "applied" | "duplicate" | "ignored";
  readonly paymentId?: string;
}

/** The provider account a payment goes through, for `accountProvider`. */
export interface PaymentAccountRef {
  readonly id: string;
  readonly reference: string;
}

export interface PaymentsOptions<
  S extends StandardSchemaV1 | undefined = undefined,
>
  extends BlockTemporalOptions, BlockTenantOptions {
  readonly transport: BlockTransport;
  /** The module schema; `defineBlocks` passes it. */
  readonly schema?: string;
  /**
   * The payment provider, such as `stripePayments()` from
   * `better-supabase/commerce`. Its `name` is the `provider` of every payment.
   */
  readonly provider?: AnyPaymentProvider;
  /**
   * The provider for a payment through a tenant's account, such as a Stripe
   * client made with `stripeAccount` for a Connect account. Its `name` must
   * match `provider`'s. Default: `provider`.
   */
  readonly accountProvider?: (account: PaymentAccountRef) => AnyPaymentProvider;
  /**
   * Reads a stored webhook payload as events for `handleWebhook`. Default:
   * `stripePaymentsEvents`.
   */
  readonly events?: (payload: unknown) => readonly PaymentsWebhookEvent[];
  /** A Standard Schema for the payment's extra columns, keyed by database name. */
  readonly fields?: S;
  /** `withBlockHooks` hooks around the client's methods. */
  readonly hooks?: NoInfer<BlockHooks<Payments<FieldsOf<S>>>>;
  /** Receives the errors `after` hooks throw. Default: `console`. */
  readonly logger?: Logger;
  readonly mappers?: readonly ErrorMapper[];
  /**
   * The retry policy a new mandate gets after a reversal: collect again
   * `afterDays` (default 3) later, at most `maxAttempts` (default 3) times,
   * then a payment request is due.
   */
  readonly mandateRetry?: MandateRetryPolicy;
}

export interface PaymentListOptions {
  readonly payable?: RecordRef;
  readonly status?: PaymentStatus;
  readonly pageSize?: number;
}

export interface Payments<
  F extends object = Record<never, never>,
> extends PaymentMandates {
  /** Connects or updates a provider account. Needs `payments.manage`. */
  saveAccount(input: PaymentAccountInput): AsyncResult<PaymentAccount>;
  accounts(): AsyncResult<readonly PaymentAccount[]>;
  /**
   * Opens a payment for a record and creates it at the provider with the
   * payment's idempotency key. Needs `payments.write`.
   */
  pay(input: PayInput<F>): AsyncResult<PayOutcome<F>>;
  /** Captures an authorized payment, all of it unless `amount` is less. */
  capture(input: {
    paymentId: string;
    amount?: Money | undefined;
  }): AsyncResult<Payment<F>>;
  /** Releases a payment that was not captured. */
  cancel(paymentId: string): AsyncResult<Payment<F>>;
  /** Refunds a succeeded payment, all that is left unless `amount` is less. */
  refund(input: RefundPaymentInput): AsyncResult<PaymentRefund>;
  getPayment(paymentId: string): AsyncResult<Payment<F>>;
  /** Latest first. A capped convenience; `paymentPage` pages. */
  payments(options?: PaymentListOptions): AsyncResult<readonly Payment<F>[]>;
  paymentPage(options?: PageOptions): AsyncResult<ListPage<Payment<F>>>;
  paymentFacets(options?: FacetOptions): AsyncResult<readonly FacetResult[]>;
  paymentCount(options?: CountOptions): AsyncResult<Count>;
  refunds(paymentId: string): AsyncResult<readonly PaymentRefund[]>;
  disputes(options?: {
    readonly status?: PaymentDisputeStatus;
  }): AsyncResult<readonly PaymentDispute[]>;
  saveMethod(input: SavePaymentMethodInput): AsyncResult<SavedPaymentMethod>;
  methods(options?: {
    readonly payer?: RecordRef;
  }): AsyncResult<readonly SavedPaymentMethod[]>;
  deleteMethod(methodId: string): AsyncResult<SavedPaymentMethod>;
  /**
   * Applies one provider event, once per event id. Needs the service role: run
   * it from the webhook inbox worker.
   */
  applyEvent(event: PaymentsWebhookEvent): AsyncResult<PaymentEventOutcome>;
  /**
   * Reads a verified webhook payload (a message the webhook inbox stored) with
   * the `events` option and applies each event.
   */
  handleWebhook(payload: unknown): AsyncResult<readonly PaymentEventOutcome[]>;
  /** Verifies a delivery with the provider and applies its payment events. */
  webhook(input: WebhookInput): AsyncResult<readonly PaymentEventOutcome[]>;
}

const failure = (hint: string, message: string): DbError =>
  dbError("invalid_request", message, { hint });

function optional<K extends string, V>(
  key: K,
  value: V | undefined,
): { readonly [P in K]?: V } {
  // SAFETY: a one-key object literal for the key the caller names.
  return (value === undefined ? {} : { [key]: value }) as {
    readonly [P in K]?: V;
  };
}

function optionalInstant(
  value: unknown,
  field: string,
): Temporal.Instant | undefined {
  return value === null || value === undefined
    ? undefined
    : requiredInstant(value, field);
}

const objectOf = (value: unknown): Readonly<Record<string, unknown>> =>
  isRecord(value) ? value : {};

function accountOf(value: unknown, fn: string): PaymentAccount {
  const row = recordOf(value, fn);

  return {
    id: textOf(row["id"]),
    organizationId: textOf(row["organizationId"]),
    provider: textOf(row["provider"]),
    reference: textOf(row["reference"]),
    // SAFETY: the SQL check constraint limits status to these values.
    status: textOf(row["status"]) as PaymentAccountStatus,
    capabilities: objectOf(row["capabilities"]),
    isDefault: row["isDefault"] === true,
    ...optional("credentialRef", optionalText(row["credentialRef"])),
    createdAt: requiredInstant(row["createdAt"], "createdAt"),
    updatedAt: requiredInstant(row["updatedAt"], "updatedAt"),
  };
}

function paymentOf(value: unknown, fn: string): Payment {
  const row = recordOf(value, fn);
  const currency = row["currency"];
  const amount = (field: string): Money => moneyOf(row[field], currency, field);

  return {
    id: textOf(row["id"]),
    organizationId: textOf(row["organizationId"]),
    payable: { type: textOf(row["subjectType"]), id: textOf(row["subjectId"]) },
    ...optional("accountId", optionalText(row["accountId"])),
    ...optional("accountReference", optionalText(row["accountReference"])),
    provider: textOf(row["provider"]),
    ...optional("reference", optionalText(row["reference"])),
    idempotencyKey: textOf(row["idempotencyKey"]),
    amount: amount("amount"),
    captured: amount("captured"),
    refunded: amount("refunded"),
    // SAFETY: the SQL check constraint limits status to these values.
    status: textOf(row["status"]) as PaymentStatus,
    captureMethod: row["captureMethod"] === "manual" ? "manual" : "automatic",
    ...optional("customer", optionalText(row["customer"])),
    ...optional("failureCode", optionalText(row["failureCode"])),
    ...optional("failureReason", optionalText(row["failureReason"])),
    ...optional("description", optionalText(row["description"])),
    metadata: objectOf(row["metadata"]),
    ...optional("settledAt", optionalInstant(row["settledAt"], "settledAt")),
    ...optional("createdBy", optionalText(row["createdBy"])),
    createdAt: requiredInstant(row["createdAt"], "createdAt"),
    updatedAt: requiredInstant(row["updatedAt"], "updatedAt"),
    fields: objectOf(row["fields"]),
  };
}

function refundOf(value: unknown, fn: string): PaymentRefund {
  const row = recordOf(value, fn);

  return {
    id: textOf(row["id"]),
    organizationId: textOf(row["organizationId"]),
    paymentId: textOf(row["paymentId"]),
    ...optional("reference", optionalText(row["reference"])),
    idempotencyKey: textOf(row["idempotencyKey"]),
    amount: moneyOf(row["amount"], row["currency"], "amount"),
    // SAFETY: the SQL check constraint limits status to these values.
    status: textOf(row["status"]) as PaymentRefundStatus,
    ...optional("reason", optionalText(row["reason"])),
    ...optional("settledAt", optionalInstant(row["settledAt"], "settledAt")),
    createdAt: requiredInstant(row["createdAt"], "createdAt"),
    updatedAt: requiredInstant(row["updatedAt"], "updatedAt"),
  };
}

function disputeOf(value: unknown, fn: string): PaymentDispute {
  const row = recordOf(value, fn);

  return {
    id: textOf(row["id"]),
    organizationId: textOf(row["organizationId"]),
    paymentId: textOf(row["paymentId"]),
    reference: textOf(row["reference"]),
    amount: moneyOf(row["amount"], row["currency"], "amount"),
    // SAFETY: the SQL check constraint limits status to these values.
    status: textOf(row["status"]) as PaymentDisputeStatus,
    ...optional("reason", optionalText(row["reason"])),
    ...optional(
      "evidenceDueAt",
      optionalInstant(row["evidenceDueAt"], "evidenceDueAt"),
    ),
    ...optional("closedAt", optionalInstant(row["closedAt"], "closedAt")),
    createdAt: requiredInstant(row["createdAt"], "createdAt"),
    updatedAt: requiredInstant(row["updatedAt"], "updatedAt"),
  };
}

function methodOf(value: unknown, fn: string): SavedPaymentMethod {
  const row = recordOf(value, fn);
  const mandate = optionalText(row["mandateStatus"]);

  return {
    id: textOf(row["id"]),
    organizationId: textOf(row["organizationId"]),
    payer: { type: textOf(row["payerType"]), id: textOf(row["payerId"]) },
    provider: textOf(row["provider"]),
    ...optional("customer", optionalText(row["customer"])),
    reference: textOf(row["reference"]),
    type: textOf(row["type"]),
    ...optional("brand", optionalText(row["brand"])),
    ...optional("last4", optionalText(row["last4"])),
    ...optional("expires", optionalText(row["expires"])),
    ...optional("mandateReference", optionalText(row["mandateReference"])),
    // SAFETY: the SQL check constraint limits mandate_status to these values.
    ...optional(
      "mandateStatus",
      mandate as SavedPaymentMethod["mandateStatus"],
    ),
    isDefault: row["isDefault"] === true,
    createdAt: requiredInstant(row["createdAt"], "createdAt"),
    updatedAt: requiredInstant(row["updatedAt"], "updatedAt"),
  };
}

function outcomeOf(value: unknown, fn: string): PaymentEventOutcome {
  const row = recordOf(value, fn);
  const outcome = row["outcome"];

  return {
    eventId: textOf(row["eventId"]),
    type: textOf(row["type"]),
    outcome:
      outcome === "duplicate" || outcome === "ignored" ? outcome : "applied",
    ...optional("paymentId", optionalText(row["paymentId"])),
  };
}

/** The `event` argument of `apply_payment_event`. */
function eventArg(event: PaymentsWebhookEvent): Record<string, unknown> {
  switch (event.kind) {
    case "payment": {
      const { event: shared } = event;

      return {
        id: shared.id,
        type: shared.type,
        paymentId: shared.paymentId,
        ...optional("reference", shared.reference),
        ...optional(
          "amount",
          shared.amount ? amountText(shared.amount) : undefined,
        ),
        ...optional("refundId", shared.refundId),
        ...optional("failureCode", shared.failure?.code),
        ...optional("failureReason", shared.failure?.reason),
      };
    }

    case "dispute": {
      return {
        id: event.id,
        type: event.type,
        paymentId: event.paymentId,
        ...optional(
          "amount",
          event.amount ? amountText(event.amount) : undefined,
        ),
        dispute: {
          id: event.disputeId,
          status: event.status,
          ...optional("reason", event.reason),
          ...optional("evidenceDueAt", event.evidenceDueAt?.toString()),
        },
      };
    }

    case "account": {
      return {
        id: event.id,
        type: "account.updated",
        account: {
          id: event.accountId,
          status: event.status,
          ...optional("capabilities", event.capabilities),
        },
      };
    }

    default: {
      const never: never = event;

      return never;
    }
  }
}

/** The provider's status, in the block's spelling. */
const statusArg = (status: ProviderPayment["status"]): string =>
  status === "canceled" ? "cancelled" : status;

/** The `payments` SQL module as typed calls, with the provider around it. */
export function createPayments<
  S extends StandardSchemaV1 | undefined = undefined,
>(options: PaymentsOptions<S>): Payments<FieldsOf<S>> {
  type F = FieldsOf<S>;

  applyTemporal(options);
  const call = blockCall(options.transport, options.schema, options.mappers);
  const tenant = (): AsyncResult<string> => requireTenant(options.tenant);

  const provider = options.provider
    ? paymentProviderOf(options.provider)
    : undefined;

  const events = options.events ?? stripePaymentsEvents;

  const fields: BlockFields<F> = blockFields(options.fields, "payment fields");

  const payment =
    (fn: string) =>
    (value: unknown): Payment =>
      paymentOf(value, fn);

  const noProvider = (what: string): AsyncResult<never> =>
    AsyncResult.err(
      failure("PAYMENTS_NO_PROVIDER", `${what} needs a payments provider`),
    );

  /** The provider for a payment: its account's, else the platform's. */
  const providerFor = (stored: Payment): Result<AnyPaymentProvider> => {
    if (!provider) {
      return err(
        failure("PAYMENTS_NO_PROVIDER", "this needs a payments provider"),
      );
    }

    const chosen =
      stored.accountId !== undefined &&
      stored.accountReference !== undefined &&
      options.accountProvider
        ? paymentProviderOf(
            options.accountProvider({
              id: stored.accountId,
              reference: stored.accountReference,
            }),
          )
        : provider;

    return chosen.name === stored.provider
      ? ok(chosen)
      : err(
          failure(
            "PAYMENTS_NO_PROVIDER",
            `this payment is taken by ${stored.provider}, not ${chosen.name}`,
          ),
        );
  };

  const getPayment = (paymentId: string): AsyncResult<Payment> =>
    call("get_payment", { payment_id: paymentId }, payment("get_payment"));

  const sync = (
    paymentId: string,
    made: ProviderPayment,
    decline?: { readonly code?: string; readonly reason?: string },
  ): AsyncResult<Payment> =>
    call(
      "sync_payment",
      {
        payment_id: paymentId,
        reference: made.id,
        status: statusArg(made.status),
        captured: amountText(made.captured),
        refunded: amountText(made.refunded),
        failure_code: decline?.code ?? null,
        failure_reason: decline?.reason ?? null,
      },
      payment("sync_payment"),
    );

  const list = entityList({
    entity: "payment",
    surface: paymentListSurface,
    call,
    tenant,
    fn: "list_payments",
    rowOf: paymentOf,
  });

  const applyEvent: Payments<F>["applyEvent"] = (event) =>
    call(
      "apply_payment_event",
      { provider: provider?.name ?? "stripe", event: eventArg(event) },
      (value) => outcomeOf(value, "apply_payment_event"),
    );

  const applyAll = (
    found: readonly PaymentsWebhookEvent[],
  ): AsyncResult<readonly PaymentEventOutcome[]> =>
    AsyncResult.from(async () => {
      const outcomes: PaymentEventOutcome[] = [];

      for (const event of found) {
        const applied = await applyEvent(event);

        if (!applied.ok) {
          return applied;
        }

        outcomes.push(applied.data);
      }

      return ok(outcomes);
    });

  const client: Payments<F> = {
    ...mandateMethods({
      call,
      tenant,
      retry: options.mandateRetry,
      pay: (input) => client.pay(input),
    }),
    saveAccount: (input) =>
      tenant().andThen((organizationId) =>
        call(
          "save_payment_account",
          {
            tenant: organizationId,
            provider: input.provider,
            reference: input.reference,
            status: input.status ?? "pending",
            capabilities: input.capabilities ?? null,
            is_default: input.isDefault ?? null,
            credential_ref: input.credentialRef ?? null,
          },
          (value) => accountOf(value, "save_payment_account"),
        ),
      ),
    accounts: () =>
      tenant().andThen((organizationId) =>
        call("list_payment_accounts", { tenant: organizationId }, (value) =>
          recordsOf(value, "list_payment_accounts").map((row) =>
            accountOf(row, "list_payment_accounts"),
          ),
        ),
      ),
    pay: (input) => {
      if (!provider) {
        return noProvider("pay");
      }

      const invalid = invalidPaymentAmount(input.amount);

      if (invalid) {
        return AsyncResult.err(invalid);
      }

      return fields.args(input.fields).andThen((checked) =>
        tenant()
          .andThen((organizationId) =>
            call(
              "open_payment",
              {
                tenant: organizationId,
                subject_type: input.payable.type,
                subject_id: input.payable.id,
                amount: amountText(input.amount),
                currency: input.amount.currency,
                idempotency_key: input.idempotencyKey,
                provider: provider.name,
                account_id: input.accountId ?? null,
                capture_method: input.capture ?? "automatic",
                customer: input.customer ?? null,
                description: input.description ?? null,
                metadata: input.metadata ?? null,
                ...(checked === undefined ? {} : { fields: checked }),
              },
              payment("open_payment"),
            ),
          )
          .andThen((opened) =>
            AsyncResult.from(async (): Promise<Result<PayOutcome<F>>> => {
              if (
                opened.status === "succeeded" ||
                opened.status === "cancelled"
              ) {
                return fields
                  .row(opened)
                  .map((stored) => ({ payment: stored }));
              }

              const chosen = providerFor(opened);

              if (!chosen.ok) {
                return chosen;
              }

              const made = await chosen.data.createPayment(
                {
                  amount: opened.amount,
                  reference: opened.id,
                  capture: opened.captureMethod,
                  ...optional("customer", input.customer),
                  ...optional("description", input.description),
                  ...optional("returnUrl", input.returnUrl),
                  ...optional("metadata", input.metadata),
                },
                { idempotencyKey: `payment:${opened.id}` },
              );

              if (!made.ok) {
                return made;
              }

              const stored = await sync(opened.id, made.data).andThen(
                fields.row,
              );

              if (!stored.ok) {
                return stored;
              }

              return ok({
                payment: stored.data,
                ...optional("clientSecret", made.data.clientSecret),
                ...optional("redirectUrl", made.data.redirectUrl),
              });
            }),
          ),
      );
    },
    capture: ({ paymentId, amount }) =>
      getPayment(paymentId)
        .andThen((stored) =>
          AsyncResult.from(async (): Promise<Result<Payment>> => {
            const chosen = providerFor(stored);

            if (!chosen.ok) {
              return chosen;
            }

            if (stored.reference === undefined) {
              return err(
                failure(
                  "PAYMENT_NOT_CAPTURABLE",
                  "the provider has not made this payment yet",
                ),
              );
            }

            const captured = await chosen.data.capture(
              stored.reference,
              amount === undefined ? {} : { amount },
              { idempotencyKey: `capture:${stored.id}` },
            );

            return captured.ok ? sync(stored.id, captured.data) : captured;
          }),
        )
        .andThen(fields.row),
    cancel: (paymentId) =>
      getPayment(paymentId)
        .andThen((stored) =>
          AsyncResult.from(async (): Promise<Result<Payment>> => {
            const chosen = providerFor(stored);

            if (!chosen.ok) {
              return chosen;
            }

            if (stored.reference === undefined) {
              return sync(stored.id, {
                id: "",
                provider: stored.provider,
                status: "canceled",
                amount: stored.amount,
                captured: stored.captured,
                refunded: stored.refunded,
                reference: stored.id,
                metadata: {},
              });
            }

            if (!chosen.data.cancel) {
              return err(
                failure(
                  "PAYMENTS_NO_PROVIDER",
                  `${chosen.data.name} can't cancel a payment`,
                ),
              );
            }

            const cancelled = await chosen.data.cancel(stored.reference, {
              idempotencyKey: `cancel:${stored.id}`,
            });

            return cancelled.ok ? sync(stored.id, cancelled.data) : cancelled;
          }),
        )
        .andThen(fields.row),
    refund: (input) => {
      if (input.amount !== undefined) {
        const invalid = invalidPaymentAmount(input.amount);

        if (invalid) {
          return AsyncResult.err(invalid);
        }
      }

      return getPayment(input.paymentId).andThen((stored) =>
        AsyncResult.from(async (): Promise<Result<PaymentRefund>> => {
          const chosen = providerFor(stored);

          if (!chosen.ok) {
            return chosen;
          }

          const opened = await call(
            "open_payment_refund",
            {
              payment_id: stored.id,
              amount: input.amount ? amountText(input.amount) : null,
              reason: input.reason ?? null,
              idempotency_key: input.idempotencyKey ?? null,
            },
            (value) => refundOf(value, "open_payment_refund"),
          );

          if (!opened.ok) {
            return opened;
          }

          if (opened.data.status !== "pending" || !stored.reference) {
            return opened;
          }

          const made = await chosen.data.refund(
            stored.reference,
            { amount: opened.data.amount, ...optional("reason", input.reason) },
            { idempotencyKey: `refund:${opened.data.id}` },
          );

          if (!made.ok) {
            return made;
          }

          return call(
            "sync_payment_refund",
            {
              refund_id: opened.data.id,
              reference: made.data.id,
              status:
                made.data.status === "canceled"
                  ? "cancelled"
                  : made.data.status,
            },
            (value) => refundOf(value, "sync_payment_refund"),
          );
        }),
      );
    },
    getPayment: (paymentId) => getPayment(paymentId).andThen(fields.row),
    payments: (options = {}) =>
      tenant().andThen((organizationId) =>
        call(
          "list_payments",
          {
            tenant: organizationId,
            filters: {
              ...(options.payable
                ? {
                    subjectType: options.payable.type,
                    subjectId: options.payable.id,
                  }
                : {}),
              ...optional("status", options.status),
              ...optional("limit", options.pageSize),
            },
          },
          (value) =>
            recordsOf(value, "list_payments").map(payment("list_payments")),
        ).andThen(fields.rows),
      ),
    paymentPage: (page = {}) =>
      list
        .page(page)
        .andThen((read) =>
          fields.rows(read.items).map((items) => ({ ...read, items })),
        ),
    paymentFacets: list.facets,
    paymentCount: list.count,
    refunds: (paymentId) =>
      call("list_payment_refunds", { payment_id: paymentId }, (value) =>
        recordsOf(value, "list_payment_refunds").map((row) =>
          refundOf(row, "list_payment_refunds"),
        ),
      ),
    disputes: (options = {}) =>
      tenant().andThen((organizationId) =>
        call(
          "list_payment_disputes",
          { tenant: organizationId, status: options.status ?? null },
          (value) =>
            recordsOf(value, "list_payment_disputes").map((row) =>
              disputeOf(row, "list_payment_disputes"),
            ),
        ),
      ),
    saveMethod: (input) => {
      const name = input.provider ?? provider?.name;

      if (name === undefined) {
        return noProvider("saveMethod");
      }

      return tenant().andThen((organizationId) =>
        call(
          "save_payment_method",
          {
            tenant: organizationId,
            payer_type: input.payer.type,
            payer_id: input.payer.id,
            provider: name,
            method: {
              reference: input.reference,
              type: input.type,
              ...optional("customer", input.customer),
              ...optional("brand", input.brand),
              ...optional("last4", input.last4),
              ...optional("expires", input.expires),
              ...optional("mandateReference", input.mandateReference),
              ...optional("mandateStatus", input.mandateStatus),
              ...optional("isDefault", input.isDefault),
            },
          },
          (value) => methodOf(value, "save_payment_method"),
        ),
      );
    },
    methods: (options = {}) =>
      tenant().andThen((organizationId) =>
        call(
          "list_payment_methods",
          {
            tenant: organizationId,
            payer_type: options.payer?.type ?? null,
            payer_id: options.payer?.id ?? null,
          },
          (value) =>
            recordsOf(value, "list_payment_methods").map((row) =>
              methodOf(row, "list_payment_methods"),
            ),
        ),
      ),
    deleteMethod: (methodId) =>
      call("delete_payment_method", { method_id: methodId }, (value) =>
        methodOf(value, "delete_payment_method"),
      ),
    applyEvent,
    handleWebhook: (payload) => applyAll(events(payload)),
    webhook: (input) => {
      if (!provider) {
        return noProvider("webhook");
      }

      return AsyncResult.from(async () => {
        const parsed = await provider.parseWebhook(input);

        return parsed.ok
          ? applyAll(parsed.data.map((event) => ({ kind: "payment", event })))
          : parsed;
      });
    },
  };

  return withBlockHooks(client, options.hooks, {
    block: "payments",
    ...(options.logger ? { logger: options.logger } : {}),
  });
}
