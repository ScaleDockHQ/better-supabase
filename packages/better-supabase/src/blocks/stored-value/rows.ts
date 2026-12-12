import type {
  ValueBalance,
  ValueExpiredLot,
  ValueLiability,
  ValueLot,
  ValueLotSource,
  ValueLotStatus,
  ValueMovement,
  ValueMovementKind,
  ValueWallet,
  ValueWalletKind,
  ValueWalletStatus,
} from "./types.ts";

import { bigintOf } from "../../core/block-helpers.ts";
import { isRecord } from "../../core/guards.ts";
import { moneyOf } from "../money-codec.ts";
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

const instantOf = (
  value: unknown,
  field: string,
): Temporal.Instant | undefined =>
  value === null || value === undefined
    ? undefined
    : requiredInstant(value, field);

const referenceOf = (
  type: unknown,
  id: unknown,
): { readonly type: string; readonly id: string } | undefined => {
  const kind = optionalText(type);
  const key = optionalText(id);

  return kind === undefined || key === undefined
    ? undefined
    : { type: kind, id: key };
};

export function walletOf(value: unknown, fn: string): ValueWallet {
  const row = recordOf(value, fn);
  const party = referenceOf(row["partyType"], row["partyId"]);
  const hint = optionalText(row["codeHint"]);
  const createdBy = optionalText(row["createdBy"]);

  return {
    id: textOf(row["id"]),
    organizationId: textOf(row["organizationId"]),
    ...optional("party", party),
    // SAFETY: the SQL check constraint limits kind to these values.
    kind: textOf(row["kind"]) as ValueWalletKind,
    unit: textOf(row["unit"]),
    name: textOf(row["name"]),
    // SAFETY: the SQL check constraint limits status to these values.
    status: textOf(row["status"]) as ValueWalletStatus,
    ...optional("codeHint", hint),
    balance: bigintOf(row["balance"], "balance"),
    metadata: isRecord(row["metadata"]) ? row["metadata"] : {},
    ...optional("createdBy", createdBy),
    createdAt: requiredInstant(row["createdAt"], "createdAt"),
    updatedAt: requiredInstant(row["updatedAt"], "updatedAt"),
    fields: isRecord(row["fields"]) ? row["fields"] : {},
  };
}

export function lotOf(value: unknown, fn: string): ValueLot {
  const row = recordOf(value, fn);
  const currency = optionalText(row["fundingCurrency"]);
  const expiresAt = instantOf(row["expiresAt"], "expiresAt");
  const reference = referenceOf(row["referenceType"], row["referenceId"]);
  const note = optionalText(row["note"]);

  return {
    id: textOf(row["id"]),
    walletId: textOf(row["walletId"]),
    quantity: bigintOf(row["quantity"], "quantity"),
    remaining: bigintOf(row["remaining"], "remaining"),
    paid: bigintOf(row["paid"], "paid"),
    ...optional("fundingCurrency", currency),
    released: bigintOf(row["released"], "released"),
    refunded: bigintOf(row["refunded"], "refunded"),
    ...optional("expiresAt", expiresAt),
    // SAFETY: the SQL check constraint limits status to these values.
    status: textOf(row["status"]) as ValueLotStatus,
    // SAFETY: the SQL check constraint limits source to these values.
    source: textOf(row["source"]) as ValueLotSource,
    ...optional("reference", reference),
    ...optional("note", note),
    createdAt: requiredInstant(row["createdAt"], "createdAt"),
  };
}

export function movementOf(value: unknown, fn: string): ValueMovement {
  const row = recordOf(value, fn);
  const lotId = optionalText(row["lotId"]);
  const currency = optionalText(row["currency"]);
  const reference = referenceOf(row["referenceType"], row["referenceId"]);
  const restores = optionalText(row["restores"]);
  const note = optionalText(row["note"]);
  const actorId = optionalText(row["actorId"]);

  return {
    id: textOf(row["id"]),
    walletId: textOf(row["walletId"]),
    ...optional("lotId", lotId),
    // SAFETY: the SQL check constraint limits kind to these values.
    kind: textOf(row["kind"]) as ValueMovementKind,
    quantity: bigintOf(row["quantity"], "quantity"),
    revenueAmount: bigintOf(row["revenueAmount"], "revenueAmount"),
    refundAmount: bigintOf(row["refundAmount"], "refundAmount"),
    ...optional("currency", currency),
    balanceAfter: bigintOf(row["balanceAfter"], "balanceAfter"),
    ...optional("reference", reference),
    ...optional("restores", restores),
    ...optional("note", note),
    ...optional("actorId", actorId),
    createdAt: requiredInstant(row["createdAt"], "createdAt"),
  };
}

export function movementsOf(
  value: unknown,
  fn: string,
): {
  readonly wallet: ValueWallet;
  readonly movements: readonly ValueMovement[];
} {
  const row = recordOf(value, fn);

  return {
    wallet: walletOf(row["wallet"], fn),
    movements: recordsOf(row["movements"], fn).map((item) =>
      movementOf(item, fn),
    ),
  };
}

export function expiredOf(
  value: unknown,
  fn: string,
): readonly ValueExpiredLot[] {
  return recordsOf(value, fn).map((row) => ({
    lotId: textOf(row["lotId"]),
    walletId: textOf(row["walletId"]),
    movementId: textOf(row["movementId"]),
    quantity: bigintOf(row["quantity"], "quantity"),
  }));
}

export function balanceOf(value: unknown, fn: string): ValueBalance {
  const row = recordOf(value, fn);
  const next = instantOf(row["nextExpiry"], "nextExpiry");

  return {
    walletId: textOf(row["walletId"]),
    // SAFETY: the SQL check constraint limits kind to these values.
    kind: textOf(row["kind"]) as ValueWalletKind,
    unit: textOf(row["unit"]),
    balance: bigintOf(row["balance"], "balance"),
    ...optional("nextExpiry", next),
  };
}

export function liabilityOf(value: unknown, fn: string): ValueLiability {
  const row = recordOf(value, fn);

  return {
    currencies: recordsOf(row["currencies"], fn).map((item) => {
      const currency = textOf(item["currency"]);

      return {
        currency,
        paid: moneyOf(item["paid"], currency, "paid"),
        released: moneyOf(item["released"], currency, "released"),
        refunded: moneyOf(item["refunded"], currency, "refunded"),
        outstanding: moneyOf(item["outstanding"], currency, "outstanding"),
      };
    }),
    units: recordsOf(row["units"], fn).map((item) => ({
      unit: textOf(item["unit"]),
      outstanding: bigintOf(item["outstanding"], "outstanding"),
    })),
  };
}

export function issueOf(
  value: unknown,
  fn: string,
): {
  readonly wallet: ValueWallet;
  readonly lot: ValueLot;
  readonly movement: ValueMovement;
  readonly code?: string;
} {
  const row = recordOf(value, fn);
  const code = optionalText(row["code"]);

  return {
    wallet: walletOf(row["wallet"], fn),
    lot: lotOf(row["lot"], fn),
    movement: movementOf(row["movement"], fn),
    ...optional("code", code),
  };
}
