import type {
  Subscription,
  SubscriptionBillingMode,
  SubscriptionBillingRun,
  SubscriptionChange,
  SubscriptionChangeKind,
  SubscriptionChangeStatus,
  SubscriptionChargeDue,
  SubscriptionChargeStatus,
  SubscriptionEntry,
  SubscriptionIntervalUnit,
  SubscriptionLine,
  SubscriptionMetrics,
  SubscriptionPeriod,
  SubscriptionPlan,
  SubscriptionStatus,
} from "./types.ts";

import { optionalPlainDateOf, plainDateOf } from "../../core/block-helpers.ts";
import { isRecord } from "../../core/guards.ts";
import { moneyOf, optionalMoneyOf } from "../money-codec.ts";
import {
  optionalText,
  recordOf,
  recordsOf,
  requiredInstant,
  textOf,
} from "../shared.ts";

export function optional<K extends string, V>(
  key: K,
  value: V | undefined,
): { readonly [P in K]?: V } {
  // SAFETY: a one-key object literal for the key the caller names.
  return (value === undefined ? {} : { [key]: value }) as {
    readonly [P in K]?: V;
  };
}

export function optionalInstant(
  value: unknown,
  field: string,
): Temporal.Instant | undefined {
  return value === null || value === undefined
    ? undefined
    : requiredInstant(value, field);
}

export function metadataOf(value: unknown): Readonly<Record<string, unknown>> {
  return isRecord(value) ? value : {};
}

export const dateText = (
  value: Temporal.PlainDate | undefined,
): string | null => (value === undefined ? null : value.toString());

export function planOf(value: unknown, fn: string): SubscriptionPlan {
  const row = recordOf(value, fn);
  const currency = row["currency"];

  return {
    id: textOf(row["id"]),
    organizationId: textOf(row["organizationId"]),
    code: textOf(row["code"]),
    name: textOf(row["name"]),
    price: moneyOf(row["price"], currency, "price"),
    // SAFETY: the SQL check constraint limits intervalUnit to these values.
    intervalUnit: textOf(row["intervalUnit"]) as SubscriptionIntervalUnit,
    intervalCount: Number(row["intervalCount"]),
    // SAFETY: the SQL check constraint limits billingMode to these values.
    billingMode: textOf(row["billingMode"]) as SubscriptionBillingMode,
    alignToPeriodStart: row["alignToPeriodStart"] === true,
    graceDays: Number(row["graceDays"]),
    active: row["active"] === true,
    prices: Array.isArray(row["prices"])
      ? row["prices"].map((item: unknown) => {
          const price = recordOf(item, fn);

          return {
            pricelist: textOf(price["pricelist"]),
            price: moneyOf(price["price"], price["currency"], "price"),
          };
        })
      : [],
    metadata: metadataOf(row["metadata"]),
    createdAt: requiredInstant(row["createdAt"], "createdAt"),
    updatedAt: requiredInstant(row["updatedAt"], "updatedAt"),
    ...optional("description", optionalText(row["description"])),
    ...optional(
      "closeAfterDays",
      row["closeAfterDays"] === null || row["closeAfterDays"] === undefined
        ? undefined
        : Number(row["closeAfterDays"]),
    ),
    ...optional(
      "termsDays",
      row["termsDays"] === null || row["termsDays"] === undefined
        ? undefined
        : Number(row["termsDays"]),
    ),
  };
}

export function subscriptionOf(value: unknown, fn: string): Subscription {
  const row = recordOf(value, fn);
  const currency = row["currency"];

  return {
    id: textOf(row["id"]),
    organizationId: textOf(row["organizationId"]),
    planId: textOf(row["planId"]),
    party: { type: textOf(row["partyType"]), id: textOf(row["partyId"]) },
    partyRole: textOf(row["partyRole"]) === "contact" ? "contact" : "company",
    title: textOf(row["title"]),
    // SAFETY: the SQL check constraint limits status to these values.
    status: textOf(row["status"]) as SubscriptionStatus,
    currency: textOf(currency),
    pricelist: textOf(row["pricelist"]),
    // SAFETY: the SQL check constraint limits billingMode to these values.
    billingMode: textOf(row["billingMode"]) as SubscriptionBillingMode,
    // SAFETY: the SQL check constraint limits intervalUnit to these values.
    intervalUnit: textOf(row["intervalUnit"]) as SubscriptionIntervalUnit,
    intervalCount: Number(row["intervalCount"]),
    alignToPeriodStart: row["alignToPeriodStart"] === true,
    startDate: plainDateOf(row["startDate"]),
    anchorDate: plainDateOf(row["anchorDate"]),
    periodNo: Number(row["periodNo"]),
    inException: row["inException"] === true,
    autopay: row["autopay"] === true,
    recurringAmount: moneyOf(
      row["recurringAmount"],
      currency,
      "recurringAmount",
    ),
    metadata: metadataOf(row["metadata"]),
    fields: isRecord(row["fields"]) ? row["fields"] : {},
    createdAt: requiredInstant(row["createdAt"], "createdAt"),
    updatedAt: requiredInstant(row["updatedAt"], "updatedAt"),
    ...optional("nextInvoiceDate", optionalPlainDateOf(row["nextInvoiceDate"])),
    ...optional("endDate", optionalPlainDateOf(row["endDate"])),
    ...optional("pausedAt", optionalInstant(row["pausedAt"], "pausedAt")),
    ...optional("resumesOn", optionalPlainDateOf(row["resumesOn"])),
    ...optional("closedAt", optionalInstant(row["closedAt"], "closedAt")),
    ...optional("closeReason", optionalText(row["closeReason"])),
    ...optional("exceptionReason", optionalText(row["exceptionReason"])),
    ...optional(
      "exceptionSince",
      optionalInstant(row["exceptionSince"], "exceptionSince"),
    ),
    ...optional("customerRef", optionalText(row["customerRef"])),
    ...optional("paymentMethodRef", optionalText(row["paymentMethodRef"])),
    ...optional("mandateRef", optionalText(row["mandateRef"])),
    ...optional("createdBy", optionalText(row["createdBy"])),
  };
}

export function lineOf(value: unknown, fn: string): SubscriptionLine {
  const row = recordOf(value, fn);
  const currency = row["currency"];

  return {
    id: textOf(row["id"]),
    subscriptionId: textOf(row["subscriptionId"]),
    kind: textOf(row["kind"]) === "addon" ? "addon" : "plan",
    description: textOf(row["description"]),
    quantity: Number(row["quantity"]),
    unitPrice: moneyOf(row["unitPrice"], currency, "unitPrice"),
    startsOn: plainDateOf(row["startsOn"]),
    ...optional("endsOn", optionalPlainDateOf(row["endsOn"])),
  };
}

export function periodOf(value: unknown, fn: string): SubscriptionPeriod {
  const row = recordOf(value, fn);
  const currency = row["currency"];

  return {
    id: textOf(row["id"]),
    subscriptionId: textOf(row["subscriptionId"]),
    periodNo: Number(row["periodNo"]),
    periodStart: plainDateOf(row["periodStart"]),
    periodEnd: plainDateOf(row["periodEnd"]),
    nominalDays: Number(row["nominalDays"]),
    recurringAmount: moneyOf(
      row["recurringAmount"],
      currency,
      "recurringAmount",
    ),
    amount: moneyOf(row["amount"], currency, "amount"),
    // SAFETY: the SQL check constraint limits chargeStatus to these values.
    chargeStatus: textOf(row["chargeStatus"]) as SubscriptionChargeStatus,
    attempts: Number(row["attempts"]),
    ...optional("invoiceId", optionalText(row["invoiceId"])),
    ...optional("invoicedOn", optionalPlainDateOf(row["invoicedOn"])),
    ...optional(
      "nextAttemptAt",
      optionalInstant(row["nextAttemptAt"], "nextAttemptAt"),
    ),
    ...optional("paymentRef", optionalText(row["paymentRef"])),
    ...optional("failureReason", optionalText(row["failureReason"])),
    ...optional("paidAt", optionalInstant(row["paidAt"], "paidAt")),
  };
}

export function entryOf(value: unknown, fn: string): SubscriptionEntry {
  const row = recordOf(value, fn);

  return {
    id: textOf(row["id"]),
    subscriptionId: textOf(row["subscriptionId"]),
    type: textOf(row["type"]),
    data: metadataOf(row["data"]),
    occurredAt: requiredInstant(row["occurredAt"], "occurredAt"),
    ...optional("actorId", optionalText(row["actorId"])),
  };
}

export function changeOf(value: unknown, fn: string): SubscriptionChange {
  const row = recordOf(value, fn);
  const amount = optionalMoneyOf(row["amount"], row["currency"], "amount");

  return {
    id: textOf(row["id"]),
    subscriptionId: textOf(row["subscriptionId"]),
    // SAFETY: the SQL check constraint limits kind to these values.
    kind: textOf(row["kind"]) as SubscriptionChangeKind,
    effectiveOn: plainDateOf(row["effectiveOn"]),
    // SAFETY: the SQL check constraint limits status to these values.
    status: textOf(row["status"]) as SubscriptionChangeStatus,
    payload: metadataOf(row["payload"]),
    createdAt: requiredInstant(row["createdAt"], "createdAt"),
    ...optional("amount", amount),
    ...optional("invoiceId", optionalText(row["invoiceId"])),
    ...optional("appliedAt", optionalInstant(row["appliedAt"], "appliedAt")),
  };
}

export function dueOf(value: unknown): SubscriptionChargeDue {
  const row = recordOf(value, "list_subscription_charges_due");

  return {
    periodId: textOf(row["periodId"]),
    subscriptionId: textOf(row["subscriptionId"]),
    invoiceId: textOf(row["invoiceId"]),
    amount: moneyOf(row["amount"], row["currency"], "amount"),
    attempt: Number(row["attempt"]),
    periodStart: plainDateOf(row["periodStart"]),
    periodEnd: plainDateOf(row["periodEnd"]),
    title: textOf(row["title"]),
    ...optional("customerRef", optionalText(row["customerRef"])),
    ...optional("paymentMethodRef", optionalText(row["paymentMethodRef"])),
  };
}

export function runOf(value: unknown): SubscriptionBillingRun {
  const row = recordOf(value, "run_subscription_billing");

  return {
    proForma: row["proForma"] === true,
    asOf: plainDateOf(row["asOf"]),
    invoices: recordsOf(row["invoices"], "run_subscription_billing").map(
      (item) => ({
        subscriptionId: textOf(item["subscriptionId"]),
        periodStart: plainDateOf(item["periodStart"]),
        periodEnd: plainDateOf(item["periodEnd"]),
        amount: moneyOf(item["amount"], item["currency"], "amount"),
        autopay: item["autopay"] === true,
        ...optional("periodId", optionalText(item["periodId"])),
        ...optional("invoiceId", optionalText(item["invoiceId"])),
      }),
    ),
    skipped: recordsOf(row["skipped"], "run_subscription_billing").map(
      (item) => ({
        subscriptionId: textOf(item["subscriptionId"]),
        reason: textOf(item["reason"]),
      }),
    ),
  };
}

export function metricsOf(value: unknown): SubscriptionMetrics {
  const row = recordOf(value, "subscription_metrics");
  const retention = row["retention"];

  return {
    asOf: plainDateOf(row["asOf"]),
    currencies: recordsOf(row["currencies"], "subscription_metrics").map(
      (item) => ({
        currency: textOf(item["currency"]),
        mrr: moneyOf(item["mrr"], item["currency"], "mrr"),
        arr: moneyOf(item["arr"], item["currency"], "arr"),
        subscriptions: Number(item["subscriptions"]),
      }),
    ),
    active: Number(row["active"]),
    paused: Number(row["paused"]),
    inException: Number(row["inException"]),
    new: Number(row["new"]),
    churned: Number(row["churned"]),
    opening: Number(row["opening"]),
    ...optional(
      "retention",
      retention === null || retention === undefined
        ? undefined
        : Number(retention),
    ),
  };
}
