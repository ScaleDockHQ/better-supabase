import type { Money } from "../../commerce/money.ts";
import type { Payment as ProviderPayment } from "../../commerce/payments.ts";
import type {
  Payment,
  PaymentAccount,
  PaymentAccountStatus,
  PaymentDispute,
  PaymentDisputeStatus,
  PaymentEventOutcome,
  PaymentPayout,
  PaymentPayoutStatus,
  PaymentRefund,
  PaymentRefundStatus,
  PaymentStatus,
  PaymentsWebhookEvent,
  SavedPaymentMethod,
} from "./payments.ts";

import { optionalPlainDateOf } from "../../core/block-helpers.ts";
import { isRecord } from "../../core/guards.ts";
import { amountText, moneyOf } from "../money-codec.ts";
import { optionalText, recordOf, requiredInstant, textOf } from "../shared.ts";

export function optional<K extends string, V>(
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

export function accountOf(value: unknown, fn: string): PaymentAccount {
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

export function paymentOf(value: unknown, fn: string): Payment {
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

export function refundOf(value: unknown, fn: string): PaymentRefund {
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

export function disputeOf(value: unknown, fn: string): PaymentDispute {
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

export function methodOf(value: unknown, fn: string): SavedPaymentMethod {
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

export function outcomeOf(value: unknown, fn: string): PaymentEventOutcome {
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

export function payoutOf(value: unknown, where: string): PaymentPayout {
  const row = recordOf(value, where);
  const currency = textOf(row["currency"]);
  const rawStatus = textOf(row["status"]);

  const status: PaymentPayoutStatus =
    rawStatus === "in_transit" ||
    rawStatus === "paid" ||
    rawStatus === "failed" ||
    rawStatus === "cancelled"
      ? rawStatus
      : rawStatus === "canceled"
        ? "cancelled"
        : "pending";

  return {
    id: textOf(row["id"]),
    organizationId: textOf(row["organizationId"]),
    ...optional("accountId", optionalText(row["accountId"])),
    provider: textOf(row["provider"]),
    reference: textOf(row["reference"]),
    amount: moneyOf(row["amount"], currency, `${where} amount`),
    status,
    ...optional("arrivalDate", optionalPlainDateOf(row["arrivalDate"])),
    ...optional("failureCode", optionalText(row["failureCode"])),
    ...optional("failureReason", optionalText(row["failureReason"])),
    createdAt: requiredInstant(row["createdAt"], `${where} createdAt`),
    updatedAt: requiredInstant(row["updatedAt"], `${where} updatedAt`),
  };
}

/** The `event` argument of `apply_payment_event`. */
export function eventArg(event: PaymentsWebhookEvent): Record<string, unknown> {
  switch (event.kind) {
    case "payment": {
      const { event: shared } = event;

      return {
        id: shared.id,
        type: shared.type,
        paymentId: shared.paymentId,
        ...optional("accountId", shared.accountId),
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
        ...optional("accountId", event.accountId),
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

    case "mandate": {
      return {
        id: event.id,
        type: "mandate.updated",
        ...optional("accountId", event.accountId),
        mandate: {
          id: event.mandateId,
          reference: event.reference,
          status: event.status,
          ...optional("paymentMethodId", event.paymentMethodId),
        },
      };
    }

    case "payout": {
      return {
        id: event.id,
        type: event.type,
        ...optional("accountId", event.accountId),
        amount: amountText(event.amount),
        payout: {
          id: event.payoutId,
          currency: event.amount.currency,
          status: event.status,
          ...optional("arrivalDate", event.arrivalDate?.toString()),
          ...optional("failureCode", event.failureCode),
          ...optional("failureReason", event.failureMessage),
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
export const statusArg = (status: ProviderPayment["status"]): string =>
  status === "canceled" ? "cancelled" : status;
