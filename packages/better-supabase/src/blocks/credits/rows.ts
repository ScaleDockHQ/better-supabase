import type { RecordRef } from "../../schema/types.ts";
import type {
  CreditAllowance,
  CreditAllowancePeriod,
  CreditBalance,
  CreditBalanceGrant,
  CreditEstimate,
  CreditGrant,
  CreditGrantKind,
  CreditGrantStatus,
  CreditLine,
  CreditMeterUse,
  CreditRate,
  CreditSlice,
  CreditSpend,
  CreditThreshold,
  CreditTransaction,
  CreditTransactionKind,
} from "./types.ts";

import {
  enumOrThrow,
  optionalInstant,
  optionalText,
  recordOf,
  recordOrEmpty,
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

/** A decimal the SQL sends as text or a number. */
function numberOf(value: unknown, field: string): number {
  const parsed =
    typeof value === "number" ? value : Number(textOf(value) || Number.NaN);

  if (!Number.isFinite(parsed)) {
    throw new TypeError(`${field}: expected a number, got ${String(value)}`);
  }

  return parsed;
}

const optionalNumber = (value: unknown, field: string): number | undefined =>
  value === null || value === undefined ? undefined : numberOf(value, field);

const GRANT_KINDS: readonly CreditGrantKind[] = [
  "allowance",
  "top_up",
  "adjustment",
];

const GRANT_STATUSES: readonly CreditGrantStatus[] = [
  "active",
  "exhausted",
  "expired",
  "revoked",
];

const TRANSACTION_KINDS: readonly CreditTransactionKind[] = [
  "grant",
  "consume",
  "adjust",
  "expire",
  "revoke",
];

const PERIODS: readonly CreditAllowancePeriod[] = [
  "day",
  "week",
  "month",
  "year",
  "billing",
];

const STATUSES = ["ok", "low", "insufficient"] as const;

function referenceOf(row: Record<string, unknown>): RecordRef | undefined {
  const type = optionalText(row["referenceType"]);
  const id = optionalText(row["referenceId"]);

  return type === undefined || id === undefined ? undefined : { type, id };
}

/** A grant with its extra columns still raw, for `blockFields` to parse. */
export function grantOf(value: unknown, fn: string): CreditGrant {
  const row = recordOf(value, fn);

  return {
    id: textOf(row["id"]),
    organizationId: textOf(row["organizationId"]),
    kind: enumOrThrow(row["kind"], GRANT_KINDS, `${fn}.kind`),
    amount: numberOf(row["amount"], `${fn}.amount`),
    remaining: numberOf(row["remaining"], `${fn}.remaining`),
    ...optional("expiresAt", optionalInstant(row["expiresAt"])),
    ...optional("periodStart", optionalInstant(row["periodStart"])),
    status: enumOrThrow(row["status"], GRANT_STATUSES, `${fn}.status`),
    ...optional("reason", optionalText(row["reason"])),
    ...optional("reference", referenceOf(row)),
    ...optional("createdBy", optionalText(row["createdBy"])),
    createdAt: requiredInstant(row["createdAt"], `${fn}.createdAt`),
    fields: recordOrEmpty(row["fields"]),
  };
}

function sliceOf(value: unknown, fn: string): CreditSlice {
  const row = recordOf(value, fn);

  return {
    grantId: textOf(row["grantId"]),
    amount: numberOf(row["amount"], `${fn}.amount`),
  };
}

export function transactionOf(value: unknown, fn: string): CreditTransaction {
  const row = recordOf(value, fn);

  return {
    id: textOf(row["id"]),
    organizationId: textOf(row["organizationId"]),
    kind: enumOrThrow(row["kind"], TRANSACTION_KINDS, `${fn}.kind`),
    amount: numberOf(row["amount"], `${fn}.amount`),
    uncovered: numberOf(row["uncovered"] ?? 0, `${fn}.uncovered`),
    ...optional("grantId", optionalText(row["grantId"])),
    ...optional("meter", optionalText(row["meter"])),
    ...optional("quantity", optionalNumber(row["quantity"], `${fn}.quantity`)),
    slices: recordsOf(row["slices"] ?? [], fn).map((slice) =>
      sliceOf(slice, `${fn}.slices`),
    ),
    balanceAfter: numberOf(row["balanceAfter"], `${fn}.balanceAfter`),
    ...optional("reason", optionalText(row["reason"])),
    ...optional("actorId", optionalText(row["actorId"])),
    createdAt: requiredInstant(row["createdAt"], `${fn}.createdAt`),
  };
}

function lineOf(value: unknown, fn: string): CreditLine {
  const row = recordOf(value, fn);

  return {
    meter: textOf(row["meter"]),
    quantity: numberOf(row["quantity"], `${fn}.quantity`),
    ...optional("unit", optionalText(row["unit"])),
    ...optional("label", optionalText(row["label"])),
    ...optional("rate", optionalNumber(row["rate"], `${fn}.rate`)),
    ...optional("per", optionalNumber(row["per"], `${fn}.per`)),
    credits: numberOf(row["credits"], `${fn}.credits`),
    priced: row["priced"] === true,
  };
}

const linesOf = (value: unknown, fn: string): readonly CreditLine[] =>
  recordsOf(value ?? [], fn).map((line) => lineOf(line, `${fn}.lines`));

export function estimateOf(value: unknown, fn: string): CreditEstimate {
  const row = recordOf(value, fn);

  return {
    lines: linesOf(row["lines"], fn),
    total: numberOf(row["total"], `${fn}.total`),
    balance: numberOf(row["balance"], `${fn}.balance`),
    after: numberOf(row["after"], `${fn}.after`),
    shortfall: numberOf(row["shortfall"], `${fn}.shortfall`),
    threshold: numberOf(row["threshold"], `${fn}.threshold`),
    status: enumOrThrow(row["status"], STATUSES, `${fn}.status`),
  };
}

export function spendOf(value: unknown, fn: string): CreditSpend {
  const row = recordOf(value, fn);

  return {
    lines: linesOf(row["lines"], fn),
    total: numberOf(row["total"], `${fn}.total`),
    recorded: row["recorded"] === true,
    balance: numberOf(row["balance"], `${fn}.balance`),
  };
}

function balanceGrantOf(value: unknown, fn: string): CreditBalanceGrant {
  const row = recordOf(value, fn);

  return {
    ...optional("id", optionalText(row["id"])),
    kind: enumOrThrow(row["kind"], GRANT_KINDS, `${fn}.kind`),
    amount: numberOf(row["amount"], `${fn}.amount`),
    remaining: numberOf(row["remaining"], `${fn}.remaining`),
    ...optional("expiresAt", optionalInstant(row["expiresAt"])),
    ...optional("reason", optionalText(row["reason"])),
  };
}

function meterUseOf(value: unknown, fn: string): CreditMeterUse {
  const row = recordOf(value, fn);

  return {
    meter: textOf(row["meter"]),
    quantity: numberOf(row["quantity"], `${fn}.quantity`),
    credits: numberOf(row["credits"], `${fn}.credits`),
    ...optional("unit", optionalText(row["unit"])),
    ...optional("label", optionalText(row["label"])),
  };
}

export function balanceOf(value: unknown, fn: string): CreditBalance {
  const row = recordOf(value, fn);
  const allowance = row["allowance"];

  return {
    organizationId: textOf(row["organizationId"]),
    balance: numberOf(row["balance"], `${fn}.balance`),
    threshold: numberOf(row["threshold"], `${fn}.threshold`),
    low: row["low"] === true,
    periodStart: requiredInstant(row["periodStart"], `${fn}.periodStart`),
    periodEnd: requiredInstant(row["periodEnd"], `${fn}.periodEnd`),
    ...(allowance === null || allowance === undefined
      ? {}
      : {
          allowance: {
            amount: numberOf(
              recordOf(allowance, fn)["amount"],
              `${fn}.allowance.amount`,
            ),
            period: enumOrThrow(
              recordOf(allowance, fn)["period"],
              PERIODS,
              `${fn}.allowance.period`,
            ),
            remaining: numberOf(
              recordOf(allowance, fn)["remaining"],
              `${fn}.allowance.remaining`,
            ),
          },
        }),
    grants: recordsOf(row["grants"] ?? [], fn).map((grant) =>
      balanceGrantOf(grant, `${fn}.grants`),
    ),
    meters: recordsOf(row["meters"] ?? [], fn).map((meter) =>
      meterUseOf(meter, `${fn}.meters`),
    ),
    used: numberOf(row["used"], `${fn}.used`),
  };
}

export function rateOf(value: unknown, fn: string): CreditRate {
  const row = recordOf(value, fn);

  return {
    meter: textOf(row["meter"]),
    credits: numberOf(row["credits"], `${fn}.credits`),
    per: numberOf(row["per"], `${fn}.per`),
    ...optional("unit", optionalText(row["unit"])),
    ...optional("label", optionalText(row["label"])),
    updatedAt: requiredInstant(row["updatedAt"], `${fn}.updatedAt`),
  };
}

export function allowanceOf(value: unknown, fn: string): CreditAllowance {
  const row = recordOf(value, fn);

  return {
    id: textOf(row["id"]),
    ...optional("organizationId", optionalText(row["organizationId"])),
    plan: textOf(row["plan"]),
    amount: numberOf(row["amount"], `${fn}.amount`),
    period: enumOrThrow(row["period"], PERIODS, `${fn}.period`),
    createdAt: requiredInstant(row["createdAt"], `${fn}.createdAt`),
    updatedAt: requiredInstant(row["updatedAt"], `${fn}.updatedAt`),
  };
}

export const thresholdOf = (value: unknown, fn: string): CreditThreshold => {
  const row = recordOf(value, fn);

  return {
    threshold: numberOf(row["threshold"], `${fn}.threshold`),
    balance: numberOf(row["balance"], `${fn}.balance`),
    updatedAt: requiredInstant(row["updatedAt"], `${fn}.updatedAt`),
  };
};
