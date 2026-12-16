import type { BlockSqlContext, ExtraColumn } from "../context.ts";

import { extraFieldsJson } from "../shared.ts";

/** The rentals module's row JSON and the ledger balances it reads. */
export interface RentalRows {
  /** The code of a rental's receivable account. */
  readonly receivableCode: (id: string) => string;
  /** The code of a rental's deposit account. */
  readonly depositCode: (id: string) => string;
  readonly balanceDue: (row: string) => string;
  readonly depositHeld: (row: string) => string;
  readonly rentalJson: (row: string) => string;
  readonly rateJson: (row: string) => string;
  readonly lineJson: (row: string) => string;
  /**
   * A line still to post on the ledger: not posted, not invoiced, and not the
   * base rent of a rental billed every period.
   */
  readonly unposted: (line: string, row: string) => string;
}

/** The SQL that reads a rental, rate or line as JSON. */
export function rentalRows(
  ctx: BlockSqlContext,
  extras: readonly ExtraColumn[],
): RentalRows {
  const ledger = ctx.of("ledger");
  const lines = ctx.table("lines");
  const periods = ctx.table("periods");
  const t = (column: string): string => ctx.col("rates", column);
  const r = (column: string): string => ctx.col("rentals", column);
  const n = (column: string): string => ctx.col("lines", column);
  const d = (column: string): string => ctx.col("periods", column);
  const la = (column: string): string => ledger.col("accounts", column);
  const lb = (column: string): string => ledger.col("balances", column);

  // Ledger accounts, debit positive: the renter's receivable, the deposit the
  // renter paid (a liability, so negative while held), and shared income
  // and cash accounts per currency.
  const receivableCode = (id: string): string =>
    `'rentals.receivable:' || ${id}::text`;

  const depositCode = (id: string): string =>
    `'rentals.deposit:' || ${id}::text`;

  const balanceOf = (row: string, code: string): string =>
    `coalesce((select y.${lb("balance")} from ${ledger.table("accounts")} x join ${ledger.table("balances")} y on y.${lb("account")} = x.${la("id")}
      where x.${la("tenant")} = ${row}.${r("tenant")} and x.${la("code")} = ${code}), 0)`;

  const balanceDue = (row: string): string =>
    balanceOf(row, receivableCode(`${row}.${r("id")}`));

  const depositHeld = (row: string): string =>
    `(-${balanceOf(row, depositCode(`${row}.${r("id")}`))})`;

  const billedAmount = (row: string): string =>
    `coalesce((select sum(p.${d("amount")}) from ${periods} p where p.${d("rental")} = ${row}.${r("id")}), 0)`;

  const linesTotal = (row: string): string =>
    `coalesce((select sum(y.${n("amount")}) from ${lines} y where y.${n("rental")} = ${row}.${r("id")}), 0)`;

  const rentalJson = (row: string): string =>
    `jsonb_build_object('id', ${row}.${r("id")}, 'organizationId', ${row}.${r("tenant")}, 'assetId', ${row}.${r("asset")}, 'kind', ${row}.${r("kind")},
      'partyType', ${row}.${r("partyType")}, 'partyId', ${row}.${r("partyId")}, 'title', ${row}.${r("title")}, 'status', ${row}.${r("status")},
      'startsAt', ${row}.${r("startsAt")}, 'endsAt', ${row}.${r("endsAt")}, 'turnoverMinutes', ${row}.${r("turnoverMinutes")}, 'blockedUntil', ${row}.${r("blockedUntil")},
      'rateId', ${row}.${r("rate")}, 'unit', ${row}.${r("unit")}, 'units', ${row}.${r("units")}, 'unitPrice', ${row}.${r("unitPrice")}::text, 'currency', ${row}.${r("currency")},
      'includedUsage', ${row}.${r("includedUsage")}::text, 'usageUnit', ${row}.${r("usageUnit")}, 'overagePrice', ${row}.${r("overagePrice")}::text,
      'latePrice', ${row}.${r("latePrice")}::text, 'graceMinutes', ${row}.${r("graceMinutes")}, 'fuelPrice', ${row}.${r("fuelPrice")}::text,
      'deposit', ${row}.${r("deposit")}::text, 'billingInterval', ${row}.${r("billingInterval")}, 'billingAnchor', ${row}.${r("billingAnchor")},
      'billedThrough', ${row}.${r("billedThrough")}, 'billedAmount', ${billedAmount(row)}::text, 'depositHeld', case when ${row}.${r("currency")} is null then '0' else ${depositHeld(row)}::text end,
      'total', ${linesTotal(row)}::text, 'balanceDue', case when ${row}.${r("currency")} is null then '0' else ${balanceDue(row)}::text end,
      'checkedOutAt', ${row}.${r("checkedOutAt")}, 'outMeter', ${row}.${r("outMeter")}::text, 'outFuel', ${row}.${r("outFuel")}, 'outNotes', ${row}.${r("outNotes")},
      'returnedAt', ${row}.${r("returnedAt")}, 'inMeter', ${row}.${r("inMeter")}::text, 'inFuel', ${row}.${r("inFuel")}, 'inNotes', ${row}.${r("inNotes")},
      'closedAt', ${row}.${r("closedAt")}, 'cancelledAt', ${row}.${r("cancelledAt")}, 'cancelReason', ${row}.${r("cancelReason")},
      'metadata', ${row}.${r("metadata")}, 'createdBy', ${row}.${r("createdBy")}, 'createdAt', ${row}.${r("createdAt")}, 'updatedAt', ${row}.${r("updatedAt")}${extraFieldsJson(row, extras)})`;

  const rateJson = (row: string): string =>
    `jsonb_build_object('id', ${row}.${t("id")}, 'organizationId', ${row}.${t("tenant")}, 'assetId', ${row}.${t("asset")}, 'assetKind', ${row}.${t("assetKind")},
      'name', ${row}.${t("name")}, 'unit', ${row}.${t("unit")}, 'price', ${row}.${t("price")}::text, 'currency', ${row}.${t("currency")}, 'minUnits', ${row}.${t("minUnits")},
      'seasonFrom', ${row}.${t("seasonFrom")}, 'seasonTo', ${row}.${t("seasonTo")}, 'includedUsage', ${row}.${t("includedUsage")}::text, 'usageUnit', ${row}.${t("usageUnit")},
      'overagePrice', ${row}.${t("overagePrice")}::text, 'latePrice', ${row}.${t("latePrice")}::text, 'graceMinutes', ${row}.${t("graceMinutes")},
      'fuelPrice', ${row}.${t("fuelPrice")}::text, 'deposit', ${row}.${t("deposit")}::text, 'turnoverMinutes', ${row}.${t("turnoverMinutes")},
      'billingInterval', ${row}.${t("billingInterval")}, 'active', ${row}.${t("active")}, 'createdAt', ${row}.${t("createdAt")}, 'updatedAt', ${row}.${t("updatedAt")})`;

  const lineJson = (row: string): string =>
    `jsonb_build_object('id', ${row}.${n("id")}, 'organizationId', ${row}.${n("tenant")}, 'rentalId', ${row}.${n("rental")}, 'kind', ${row}.${n("kind")},
      'description', ${row}.${n("description")}, 'quantity', ${row}.${n("quantity")}::text, 'unitPrice', ${row}.${n("unitPrice")}::text,
      'amount', ${row}.${n("amount")}::text, 'currency', ${row}.${n("currency")}, 'transactionId', ${row}.${n("transaction")}, 'invoiceId', ${row}.${n("invoice")},
      'createdBy', ${row}.${n("createdBy")}, 'createdAt', ${row}.${n("createdAt")})`;

  return {
    receivableCode,
    depositCode,
    balanceDue,
    depositHeld,
    rentalJson,
    rateJson,
    lineJson,
    unposted: (line: string, row: string): string =>
      `${line}.${n("transaction")} is null and ${line}.${n("invoice")} is null and (${line}.${n("kind")} <> 'base' or ${row}.${r("billingInterval")} = 'on_close')`,
  };
}
