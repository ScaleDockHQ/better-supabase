import type { Money } from "../../commerce/money.ts";
import type {
  BlockFields,
  ExtraFields,
  FieldsOf,
} from "../../core/block-fields.ts";
import type {
  Count,
  FacetResult,
  ListPage,
  PageOptions,
} from "../../core/block-helpers.ts";
import type { BlockHooks } from "../../core/block-hooks.ts";
import type { BlockTenantOptions } from "../../core/block-tenant.ts";
import type { BlockTransport } from "../../core/block-transport.ts";
import type { CountOptions, FacetOptions } from "../../core/entity-list.ts";
import type { ErrorMapper } from "../../core/errors.ts";
import type { Logger } from "../../core/logger.ts";
import type { StandardSchemaV1 } from "../../core/standard.ts";
import type { RecordRef } from "../../schema/types.ts";
import type { BlockTemporalOptions } from "../shared.ts";

import { blockFields } from "../../core/block-fields.ts";
import { optionalPlainDateOf } from "../../core/block-helpers.ts";
import { withBlockHooks } from "../../core/block-hooks.ts";
import { requireTenant } from "../../core/block-tenant.ts";
import { entityList } from "../../core/entity-list.ts";
import { dbError } from "../../core/errors.ts";
import { isRecord } from "../../core/guards.ts";
import { AsyncResult } from "../../core/result.ts";
import { amountText, moneyOf, optionalAmountText } from "../money-codec.ts";
import {
  applyTemporal,
  blockCall,
  instantArg,
  optionalText,
  recordOf,
  recordsOf,
  requiredInstant,
  textOf,
} from "../shared.ts";
import { rentalListSurface } from "./lists.ts";

/** Where a rental is: quoted, holding the asset, on the road, back, settled. */
export type RentalStatus =
  | "quote"
  | "reserved"
  | "checked_out"
  | "returned"
  | "closed"
  | "cancelled";

/** A rental to a party, or a block that keeps the asset off rent. */
export type RentalKind = "rental" | "block";

/** The unit a rate prices: a night counts nights slept, the rest started units. */
export type RentalUnit = "hour" | "day" | "night" | "week" | "month";

/**
 * How a rental bills: once when it closes (`on_close`), or every day, week or
 * month through the invoices block.
 */
export type RentalBillingInterval = "on_close" | "day" | "week" | "month";

/** What a rental line charges for. */
export type RentalLineKind =
  | "base"
  | "extra"
  | "late"
  | "usage"
  | "fuel"
  | "damage"
  | "cleaning"
  | "fee"
  | "discount";

export interface RentalsOptions<
  S extends StandardSchemaV1 | undefined = undefined,
>
  extends BlockTemporalOptions, BlockTenantOptions {
  readonly transport: BlockTransport;
  /**
   * The module schema, or its API schema: `defineBlocks` passes it from
   * `blocks.generated.ts`.
   */
  readonly schema?: string;
  /**
   * A Standard Schema for the rental's extra columns (columns the app's schema
   * files add to the table), keyed by database name. It types and parses them
   * on reads, and validates them on `create`.
   */
  readonly fields?: S;
  /** `withBlockHooks` hooks around the client's methods. */
  readonly hooks?: NoInfer<BlockHooks<Rentals<FieldsOf<S>>>>;
  /** Receives the errors `after` hooks throw. Default: `console`. */
  readonly logger?: Logger;
  readonly mappers?: readonly ErrorMapper[];
}

/** A price for renting one asset, or any asset of a kind. */
export interface RentalRate {
  readonly id: string;
  readonly organizationId: string;
  readonly assetId?: string;
  readonly assetKind?: string;
  readonly name: string;
  readonly unit: RentalUnit;
  /** Per unit. */
  readonly price: Money;
  /** The fewest units a rental pays for: a minimum stay. */
  readonly minUnits: number;
  /** The rate applies to rentals that start from this day. */
  readonly seasonFrom?: Temporal.PlainDate;
  /** The rate applies to rentals that start up to this day. */
  readonly seasonTo?: Temporal.PlainDate;
  /** Usage included per unit, such as 200 km a day. */
  readonly includedUsage?: number;
  /** The meter's unit, such as `km` or `hours`. */
  readonly usageUnit?: string;
  /** Per usage unit past the allowance. */
  readonly overagePrice: Money;
  /** Per started hour returned late, after `graceMinutes`. */
  readonly latePrice: Money;
  readonly graceMinutes: number;
  /** Per percentage point of fuel or charge missing on return. */
  readonly fuelPrice: Money;
  readonly deposit: Money;
  /** Minutes the asset stays off rent after a rental, for cleaning or transport. */
  readonly turnoverMinutes: number;
  /** How a rental at this rate bills. */
  readonly billingInterval: RentalBillingInterval;
  readonly active: boolean;
  readonly createdAt: Temporal.Instant;
  readonly updatedAt: Temporal.Instant;
}

export interface RentalRateInput {
  /** Set to update a rate; leave out to create one. */
  readonly id?: string;
  /** A rate for one asset. A rate needs this or `assetKind`. */
  readonly assetId?: string;
  /** A rate for every asset of a kind, such as `car` or `tractor`. */
  readonly assetKind?: string;
  readonly name?: string;
  readonly unit: RentalUnit;
  readonly price: Money;
  readonly minUnits?: number;
  readonly seasonFrom?: Temporal.PlainDate;
  readonly seasonTo?: Temporal.PlainDate;
  readonly includedUsage?: number;
  readonly usageUnit?: string;
  readonly overagePrice?: Money;
  readonly latePrice?: Money;
  readonly graceMinutes?: number;
  readonly fuelPrice?: Money;
  readonly deposit?: Money;
  readonly turnoverMinutes?: number;
  /**
   * Default `on_close`. `day`, `week` or `month` drafts an invoice for each
   * elapsed period through the invoices block.
   */
  readonly billingInterval?: RentalBillingInterval;
  readonly active?: boolean;
}

/** The price of a period, from the rate `quote` picked. */
export interface RentalQuote {
  readonly rateId: string;
  readonly rateName: string;
  readonly unit: RentalUnit;
  readonly units: number;
  readonly unitPrice: Money;
  /** `units` times `unitPrice`. */
  readonly amount: Money;
  /** Over the whole period. */
  readonly includedUsage?: number;
  readonly usageUnit?: string;
  readonly deposit: Money;
  /** How a rental at the rate bills. */
  readonly billingInterval: RentalBillingInterval;
  /** Whether no rental or block holds the asset then, turnover included. */
  readonly available: boolean;
}

/** An asset no rental or block holds in a period. */
export interface AvailableRentalAsset {
  readonly id: string;
  readonly name: string;
  readonly kind: string;
}

/** Readings taken when the asset leaves or comes back. */
export interface RentalHandover {
  /** Default: now. */
  readonly at?: Temporal.Instant;
  /** The odometer or hour meter. */
  readonly meter?: number;
  /** Fuel or charge level, 0 to 100. */
  readonly fuel?: number;
  readonly notes?: string;
}

export interface RentalReturn extends RentalHandover {
  /** One damage line each, charged in the rental's currency. */
  readonly damages?: readonly {
    readonly description: string;
    readonly amount: Money;
  }[];
}

/** An asset rented to a party, or blocked. `F` types the extra columns. */
export interface Rental<F extends object = Record<never, never>> {
  readonly id: string;
  readonly organizationId: string;
  readonly assetId: string;
  readonly kind: RentalKind;
  /** The renter. Absent on a block. */
  readonly party?: RecordRef;
  readonly title: string;
  readonly status: RentalStatus;
  readonly startsAt: Temporal.Instant;
  readonly endsAt: Temporal.Instant;
  readonly turnoverMinutes: number;
  /** `endsAt` plus the turnover: the asset is held until then. */
  readonly blockedUntil: Temporal.Instant;
  readonly rateId?: string;
  readonly unit?: RentalUnit;
  readonly units?: number;
  readonly unitPrice?: Money;
  /** Over the whole rental. */
  readonly includedUsage?: number;
  readonly usageUnit?: string;
  readonly overagePrice?: Money;
  readonly latePrice?: Money;
  readonly graceMinutes: number;
  readonly fuelPrice?: Money;
  readonly deposit?: Money;
  /** How the rental bills. Always `on_close` on a block. */
  readonly billingInterval: RentalBillingInterval;
  /** The day billing periods count from; absent counts from the start day. */
  readonly billingAnchor?: Temporal.PlainDate;
  /** The end of the last period billed. */
  readonly billedThrough?: Temporal.Instant;
  /** What the billed periods charged. */
  readonly billedAmount?: Money;
  /** The deposit on the rental's deposit account now. */
  readonly depositHeld?: Money;
  /** Every line, posted or not. */
  readonly total?: Money;
  /** Posted charges less payments and the deposit applied. */
  readonly balanceDue?: Money;
  readonly checkedOutAt?: Temporal.Instant;
  readonly outMeter?: number;
  readonly outFuel?: number;
  readonly outNotes?: string;
  readonly returnedAt?: Temporal.Instant;
  readonly inMeter?: number;
  readonly inFuel?: number;
  readonly inNotes?: string;
  readonly closedAt?: Temporal.Instant;
  readonly cancelledAt?: Temporal.Instant;
  readonly cancelReason?: string;
  readonly metadata: Readonly<Record<string, unknown>>;
  readonly createdBy?: string;
  readonly createdAt: Temporal.Instant;
  readonly updatedAt: Temporal.Instant;
  /** The extra columns, keyed by database name. */
  readonly fields: ExtraFields<F>;
}

export interface RentalInput<F extends object = Record<never, never>> {
  readonly assetId: string;
  readonly party: RecordRef;
  readonly startsAt: Temporal.Instant;
  readonly endsAt: Temporal.Instant;
  /** Default: the rate `quote` picks for the period. */
  readonly rateId?: string;
  /** Overrides the rate's price per unit; in the rate's currency. */
  readonly unitPrice?: Money;
  /** Default: the rate's deposit. */
  readonly deposit?: Money;
  /** Default: the rate's turnover. */
  readonly turnoverMinutes?: number;
  /** A quote holds nothing until `confirm`. */
  readonly quote?: boolean;
  /** Default: the rate's. */
  readonly billingInterval?: RentalBillingInterval;
  /**
   * The day billing periods count from, on or before the start day, such as the
   * 1st of the month to bill calendar months. Default: the start day.
   */
  readonly billingAnchor?: Temporal.PlainDate;
  /** Default: the asset's name and "rental". */
  readonly title?: string;
  readonly metadata?: Readonly<Record<string, unknown>>;
  /** The extra columns to set. */
  readonly fields?: Partial<F>;
}

export interface RentalListOptions {
  readonly status?: RentalStatus | readonly RentalStatus[];
  readonly kind?: RentalKind;
  readonly assetId?: string;
  readonly party?: RecordRef;
  /** With `to`: the rentals and blocks that hold an asset in the window. */
  readonly from?: Temporal.Instant;
  readonly to?: Temporal.Instant;
  readonly pageSize?: number;
}

/** One charge on a rental. */
export interface RentalLine {
  readonly id: string;
  readonly organizationId: string;
  readonly rentalId: string;
  readonly kind: RentalLineKind;
  readonly description: string;
  readonly quantity: number;
  readonly unitPrice: Money;
  /** Negative for a discount. */
  readonly amount: Money;
  /** Set once the line posted on the ledger. */
  readonly transactionId?: string;
  /** Set once the line went on an invoice, for a rental billed every period. */
  readonly invoiceId?: string;
  readonly createdBy?: string;
  readonly createdAt: Temporal.Instant;
}

export interface RentalLineInput {
  readonly kind: "extra" | "cleaning" | "damage" | "fee" | "discount";
  readonly description: string;
  /** Default 1. */
  readonly quantity?: number;
  /** In the rental's currency. A discount takes a positive price. */
  readonly unitPrice: Money;
}

export interface RentalPaymentInput {
  readonly amount: Money;
  readonly paidAt?: Temporal.Instant;
  /** The payment's reference; a second call with it returns the first. */
  readonly reference?: string;
}

export interface RentalPayment {
  readonly transactionId: string;
  readonly rentalId: string;
  readonly amount: Money;
  readonly balanceDue: Money;
}

/** A period a rental billed every day, week or month has invoiced. */
export interface RentalPeriod {
  readonly id: string;
  readonly organizationId: string;
  readonly rentalId: string;
  readonly periodStart: Temporal.Instant;
  readonly periodEnd: Temporal.Instant;
  /** The started days the rental held the asset in the period. */
  readonly days: number;
  /** The period's own days. */
  readonly nominalDays: number;
  readonly amount: Money;
  /** Absent when the period charged nothing. */
  readonly invoiceId?: string;
  readonly createdBy?: string;
  readonly createdAt: Temporal.Instant;
}

/** One period of a bill. */
export interface RentalBilledPeriod {
  readonly periodStart: Temporal.Instant;
  readonly periodEnd: Temporal.Instant;
  readonly days: number;
  readonly nominalDays: number;
  readonly amount: Money;
}

/** What one rental billed in a run. */
export interface RentalBill {
  readonly rentalId: string;
  /** Absent in a pro forma run, and when nothing was charged. */
  readonly invoiceId?: string;
  /** The periods and the other charges on the invoice. */
  readonly amount: Money;
  readonly billedThrough?: Temporal.Instant;
  readonly periods: readonly RentalBilledPeriod[];
}

/** The outcome of `bill`. */
export interface RentalBillingRun {
  readonly proForma: boolean;
  readonly asOf: Temporal.PlainDate;
  readonly invoices: readonly RentalBill[];
}

export interface Rentals<F extends object = Record<never, never>> {
  /** Creates or updates a rate. Needs `rentals.manage`. */
  saveRate(input: RentalRateInput): AsyncResult<RentalRate>;
  /** The rates of one asset and its kind, or all; active ones by default. */
  rates(options?: {
    readonly assetId?: string;
    readonly includeInactive?: boolean;
  }): AsyncResult<readonly RentalRate[]>;
  /**
   * Prices a period with the given rate, or picks an active rate whose season
   * holds the start day: the asset's own before those of its kind, a seasonal
   * rate before a year-round one, then the cheapest. Says whether the asset is
   * free. Fails with `RENTAL_RATE_NOT_FOUND`.
   */
  quote(input: {
    readonly assetId: string;
    readonly startsAt: Temporal.Instant;
    readonly endsAt: Temporal.Instant;
    readonly rateId?: string;
  }): AsyncResult<RentalQuote>;
  /** The assets of a kind (or any) free for a whole period, by name. */
  available(input: {
    readonly kind?: string;
    readonly startsAt: Temporal.Instant;
    readonly endsAt: Temporal.Instant;
    readonly pageSize?: number;
  }): AsyncResult<readonly AvailableRentalAsset[]>;
  /**
   * Reserves an asset for a party, or quotes it. Fails with `RENTAL_OVERLAP`
   * while another rental or block holds it.
   */
  create(input: RentalInput<F>): AsyncResult<Rental<F>>;
  /** Keeps an asset off rent for maintenance or an owner's stay. */
  block(input: {
    readonly assetId: string;
    readonly startsAt: Temporal.Instant;
    readonly endsAt: Temporal.Instant;
    readonly reason?: string;
  }): AsyncResult<Rental<F>>;
  /** Turns a quote into a reservation. */
  confirm(rentalId: string): AsyncResult<Rental<F>>;
  /** Moves the end and prices the base charge again. */
  extend(input: {
    readonly rentalId: string;
    readonly endsAt: Temporal.Instant;
  }): AsyncResult<Rental<F>>;
  /** Hands the asset over and receives the deposit. */
  checkOut(input: {
    readonly rentalId: string;
    readonly handover?: RentalHandover;
  }): AsyncResult<Rental<F>>;
  /** Takes the asset back and adds late, usage, fuel and damage charges. */
  checkIn(input: {
    readonly rentalId: string;
    readonly handover?: RentalReturn;
  }): AsyncResult<Rental<F>>;
  /** Adds an extra, cleaning, damage, fee or discount line. */
  addLine(input: {
    readonly rentalId: string;
    readonly line: RentalLineInput;
  }): AsyncResult<RentalLine>;
  /**
   * Posts the charges on the ledger, applies the deposit to the balance (unless
   * `applyDeposit` is false) and refunds the rest.
   */
  close(input: {
    readonly rentalId: string;
    readonly applyDeposit?: boolean;
  }): AsyncResult<Rental<F>>;
  /** Cancels a quote, reservation or block, with an optional fee. */
  cancel(input: {
    readonly rentalId: string;
    readonly reason?: string;
    readonly fee?: Money;
  }): AsyncResult<Rental<F>>;
  /** Moves a payment from the rental's balance due to cash. */
  recordPayment(input: {
    readonly rentalId: string;
    readonly payment: RentalPaymentInput;
  }): AsyncResult<RentalPayment>;
  /** Needs `rentals.read`. */
  get(rentalId: string): AsyncResult<Rental<F>>;
  /**
   * Latest start first.
   *
   * A capped convenience; `rentalPage` pages by keyset (ADR 1077).
   */
  list(options?: RentalListOptions): AsyncResult<readonly Rental<F>[]>;
  /** One keyset page of rentals, latest start first or by `sort`. */
  rentalPage(options?: PageOptions): AsyncResult<ListPage<Rental<F>>>;
  /** The values of each facet of rentals and their counts. */
  rentalFacets(options?: FacetOptions): AsyncResult<readonly FacetResult[]>;
  /** How many rentals match the page's filters. */
  rentalCount(options?: CountOptions): AsyncResult<Count>;
  /** A rental's charges, oldest first. */
  lines(rentalId: string): AsyncResult<readonly RentalLine[]>;
  /**
   * Drafts an invoice for each rental billed every day, week or month that is
   * on the road or returned: the periods that ended by the start of `asOf`
   * (today by default) and the charges added since its last invoice. A period
   * bills once. `proForma` shows the run and changes nothing; `rentalId` limits
   * it to one rental. Needs `rentals.manage` and the invoices block's create
   * permission.
   */
  bill(options?: {
    readonly asOf?: Temporal.PlainDate;
    readonly proForma?: boolean;
    readonly rentalId?: string;
  }): AsyncResult<RentalBillingRun>;
  /** The periods a rental has invoiced, oldest first. */
  periods(rentalId: string): AsyncResult<readonly RentalPeriod[]>;
}

function optional<K extends string, V>(
  key: K,
  value: V | undefined,
): { readonly [P in K]?: V } {
  // SAFETY: a one-key object literal for the key the caller names.
  return (value === undefined ? {} : { [key]: value }) as {
    readonly [P in K]?: V;
  };
}

const BILLING_INTERVALS: readonly RentalBillingInterval[] = [
  "on_close",
  "day",
  "week",
  "month",
];

function billingIntervalOf(value: unknown): RentalBillingInterval {
  return BILLING_INTERVALS.find((interval) => interval === value) ?? "on_close";
}

function requiredPlainDate(value: unknown): Temporal.PlainDate {
  const date = optionalPlainDateOf(value);

  if (date === undefined) {
    throw new TypeError("run_rental_billing returned no asOf date");
  }

  return date;
}

function optionalInstant(
  value: unknown,
  field: string,
): Temporal.Instant | undefined {
  return value === null || value === undefined
    ? undefined
    : requiredInstant(value, field);
}

function optionalNumber(value: unknown): number | undefined {
  if (value === null || value === undefined || value === "") {
    return undefined;
  }

  const found = Number(value);

  return Number.isFinite(found) ? found : undefined;
}

function metadataOf(value: unknown): Readonly<Record<string, unknown>> {
  if (value === null || typeof value !== "object" || Array.isArray(value)) {
    return {};
  }

  // SAFETY: a non-null, non-array object is a record of its keys.
  return value as Readonly<Record<string, unknown>>;
}

function rateOf(value: unknown, fn: string): RentalRate {
  const row = recordOf(value, fn);
  const currency = row["currency"];

  return {
    id: textOf(row["id"]),
    organizationId: textOf(row["organizationId"]),
    name: textOf(row["name"]),
    // SAFETY: the SQL check constraint limits unit to these values.
    unit: textOf(row["unit"]) as RentalUnit,
    price: moneyOf(row["price"], currency, "price"),
    minUnits: Number(row["minUnits"]),
    overagePrice: moneyOf(row["overagePrice"], currency, "overagePrice"),
    latePrice: moneyOf(row["latePrice"], currency, "latePrice"),
    graceMinutes: Number(row["graceMinutes"]),
    fuelPrice: moneyOf(row["fuelPrice"], currency, "fuelPrice"),
    deposit: moneyOf(row["deposit"], currency, "deposit"),
    turnoverMinutes: Number(row["turnoverMinutes"]),
    billingInterval: billingIntervalOf(row["billingInterval"]),
    active: row["active"] === true,
    createdAt: requiredInstant(row["createdAt"], "createdAt"),
    updatedAt: requiredInstant(row["updatedAt"], "updatedAt"),
    ...optional("assetId", optionalText(row["assetId"])),
    ...optional("assetKind", optionalText(row["assetKind"])),
    ...optional("seasonFrom", optionalPlainDateOf(row["seasonFrom"])),
    ...optional("seasonTo", optionalPlainDateOf(row["seasonTo"])),
    ...optional("includedUsage", optionalNumber(row["includedUsage"])),
    ...optional("usageUnit", optionalText(row["usageUnit"])),
  };
}

function rentalOf(value: unknown, fn: string): Rental {
  const row = recordOf(value, fn);
  const currency = optionalText(row["currency"]);
  const partyType = optionalText(row["partyType"]);
  const partyId = optionalText(row["partyId"]);

  const priced = (field: string): Money | undefined =>
    currency === undefined || row[field] === null || row[field] === undefined
      ? undefined
      : moneyOf(row[field], currency, field);

  return {
    id: textOf(row["id"]),
    organizationId: textOf(row["organizationId"]),
    assetId: textOf(row["assetId"]),
    // SAFETY: the SQL check constraint limits kind to these values.
    kind: textOf(row["kind"]) as RentalKind,
    title: textOf(row["title"]),
    // SAFETY: the SQL check constraint limits status to these values.
    status: textOf(row["status"]) as RentalStatus,
    startsAt: requiredInstant(row["startsAt"], "startsAt"),
    endsAt: requiredInstant(row["endsAt"], "endsAt"),
    turnoverMinutes: Number(row["turnoverMinutes"]),
    blockedUntil: requiredInstant(row["blockedUntil"], "blockedUntil"),
    graceMinutes: Number(row["graceMinutes"]),
    billingInterval: billingIntervalOf(row["billingInterval"]),
    metadata: metadataOf(row["metadata"]),
    fields: isRecord(row["fields"]) ? row["fields"] : {},
    createdAt: requiredInstant(row["createdAt"], "createdAt"),
    updatedAt: requiredInstant(row["updatedAt"], "updatedAt"),
    ...optional(
      "party",
      partyType === undefined || partyId === undefined
        ? undefined
        : { type: partyType, id: partyId },
    ),
    ...optional("rateId", optionalText(row["rateId"])),
    // SAFETY: the SQL check constraint limits unit to these values.
    ...optional("unit", optionalText(row["unit"]) as RentalUnit | undefined),
    ...optional("units", optionalNumber(row["units"])),
    ...optional("unitPrice", priced("unitPrice")),
    ...optional("includedUsage", optionalNumber(row["includedUsage"])),
    ...optional("usageUnit", optionalText(row["usageUnit"])),
    ...optional("overagePrice", priced("overagePrice")),
    ...optional("latePrice", priced("latePrice")),
    ...optional("fuelPrice", priced("fuelPrice")),
    ...optional("deposit", priced("deposit")),
    ...optional("billingAnchor", optionalPlainDateOf(row["billingAnchor"])),
    ...optional(
      "billedThrough",
      optionalInstant(row["billedThrough"], "billedThrough"),
    ),
    ...optional("billedAmount", priced("billedAmount")),
    ...optional("depositHeld", priced("depositHeld")),
    ...optional("total", priced("total")),
    ...optional("balanceDue", priced("balanceDue")),
    ...optional(
      "checkedOutAt",
      optionalInstant(row["checkedOutAt"], "checkedOutAt"),
    ),
    ...optional("outMeter", optionalNumber(row["outMeter"])),
    ...optional("outFuel", optionalNumber(row["outFuel"])),
    ...optional("outNotes", optionalText(row["outNotes"])),
    ...optional("returnedAt", optionalInstant(row["returnedAt"], "returnedAt")),
    ...optional("inMeter", optionalNumber(row["inMeter"])),
    ...optional("inFuel", optionalNumber(row["inFuel"])),
    ...optional("inNotes", optionalText(row["inNotes"])),
    ...optional("closedAt", optionalInstant(row["closedAt"], "closedAt")),
    ...optional(
      "cancelledAt",
      optionalInstant(row["cancelledAt"], "cancelledAt"),
    ),
    ...optional("cancelReason", optionalText(row["cancelReason"])),
    ...optional("createdBy", optionalText(row["createdBy"])),
  };
}

function lineOf(value: unknown, fn: string): RentalLine {
  const row = recordOf(value, fn);
  const currency = row["currency"];

  return {
    id: textOf(row["id"]),
    organizationId: textOf(row["organizationId"]),
    rentalId: textOf(row["rentalId"]),
    // SAFETY: the SQL check constraint limits kind to these values.
    kind: textOf(row["kind"]) as RentalLineKind,
    description: textOf(row["description"]),
    quantity: Number(row["quantity"]),
    unitPrice: moneyOf(row["unitPrice"], currency, "unitPrice"),
    amount: moneyOf(row["amount"], currency, "amount"),
    createdAt: requiredInstant(row["createdAt"], "createdAt"),
    ...optional("transactionId", optionalText(row["transactionId"])),
    ...optional("invoiceId", optionalText(row["invoiceId"])),
    ...optional("createdBy", optionalText(row["createdBy"])),
  };
}

function periodOf(value: unknown, fn: string): RentalPeriod {
  const row = recordOf(value, fn);

  return {
    id: textOf(row["id"]),
    organizationId: textOf(row["organizationId"]),
    rentalId: textOf(row["rentalId"]),
    periodStart: requiredInstant(row["periodStart"], "periodStart"),
    periodEnd: requiredInstant(row["periodEnd"], "periodEnd"),
    days: Number(row["days"]),
    nominalDays: Number(row["nominalDays"]),
    amount: moneyOf(row["amount"], row["currency"], "amount"),
    createdAt: requiredInstant(row["createdAt"], "createdAt"),
    ...optional("invoiceId", optionalText(row["invoiceId"])),
    ...optional("createdBy", optionalText(row["createdBy"])),
  };
}

function billOf(value: unknown): RentalBill {
  const row = recordOf(value, "run_rental_billing");
  const currency = row["currency"];

  return {
    rentalId: textOf(row["rentalId"]),
    amount: moneyOf(row["amount"], currency, "amount"),
    periods: recordsOf(row["periods"], "run_rental_billing").map((period) => ({
      periodStart: requiredInstant(period["periodStart"], "periodStart"),
      periodEnd: requiredInstant(period["periodEnd"], "periodEnd"),
      days: Number(period["days"]),
      nominalDays: Number(period["nominalDays"]),
      amount: moneyOf(period["amount"], currency, "amount"),
    })),
    ...optional("invoiceId", optionalText(row["invoiceId"])),
    ...optional(
      "billedThrough",
      optionalInstant(row["billedThrough"], "billedThrough"),
    ),
  };
}

function billingRunOf(value: unknown): RentalBillingRun {
  const row = recordOf(value, "run_rental_billing");

  return {
    proForma: row["proForma"] === true,
    asOf: requiredPlainDate(row["asOf"]),
    invoices: recordsOf(row["invoices"], "run_rental_billing").map(billOf),
  };
}

function quoteOf(value: unknown): RentalQuote {
  const row = recordOf(value, "quote_rental");
  const currency = row["currency"];

  return {
    rateId: textOf(row["rateId"]),
    rateName: textOf(row["rateName"]),
    // SAFETY: the SQL check constraint limits unit to these values.
    unit: textOf(row["unit"]) as RentalUnit,
    units: Number(row["units"]),
    unitPrice: moneyOf(row["unitPrice"], currency, "unitPrice"),
    amount: moneyOf(row["amount"], currency, "amount"),
    deposit: moneyOf(row["deposit"], currency, "deposit"),
    billingInterval: billingIntervalOf(row["billingInterval"]),
    available: row["available"] === true,
    ...optional("includedUsage", optionalNumber(row["includedUsage"])),
    ...optional("usageUnit", optionalText(row["usageUnit"])),
  };
}

const mismatch = (message: string) =>
  AsyncResult.err(
    dbError("invalid_input", message, { hint: "RENTAL_TERMS_INVALID" }),
  );

/** The `rentals` SQL module as typed calls. */
export function createRentals<
  S extends StandardSchemaV1 | undefined = undefined,
>(options: RentalsOptions<S>): Rentals<FieldsOf<S>> {
  type F = FieldsOf<S>;

  applyTemporal(options);
  const call = blockCall(options.transport, options.schema, options.mappers);
  const tenant = (): AsyncResult<string> => requireTenant(options.tenant);

  const rental =
    (fn: string) =>
    (value: unknown): Rental =>
      rentalOf(value, fn);

  const fields: BlockFields<F> = blockFields(options.fields, "rental fields");

  const rentals = entityList({
    entity: "rental",
    surface: rentalListSurface,
    call,
    tenant,
    fn: "list_rentals",
    rowOf: rentalOf,
  });

  const client: Rentals<F> = {
    saveRate: (input) => {
      const others = [
        input.overagePrice,
        input.latePrice,
        input.fuelPrice,
        input.deposit,
      ];

      if (
        others.some(
          (value) =>
            value !== undefined && value.currency !== input.price.currency,
        )
      ) {
        return mismatch("every amount of a rate is in its price's currency");
      }

      return tenant().andThen((organizationId) =>
        call(
          "save_rental_rate",
          {
            tenant: organizationId,
            item: {
              ...optional("id", input.id),
              ...optional("assetId", input.assetId),
              ...optional("assetKind", input.assetKind),
              ...optional("name", input.name),
              unit: input.unit,
              price: amountText(input.price),
              currency: input.price.currency,
              ...optional("minUnits", input.minUnits),
              ...optional("seasonFrom", input.seasonFrom?.toString()),
              ...optional("seasonTo", input.seasonTo?.toString()),
              ...optional("includedUsage", input.includedUsage),
              ...optional("usageUnit", input.usageUnit),
              ...optional(
                "overagePrice",
                optionalAmountText(input.overagePrice) ?? undefined,
              ),
              ...optional(
                "latePrice",
                optionalAmountText(input.latePrice) ?? undefined,
              ),
              ...optional("graceMinutes", input.graceMinutes),
              ...optional(
                "fuelPrice",
                optionalAmountText(input.fuelPrice) ?? undefined,
              ),
              ...optional(
                "deposit",
                optionalAmountText(input.deposit) ?? undefined,
              ),
              ...optional("turnoverMinutes", input.turnoverMinutes),
              ...optional("billingInterval", input.billingInterval),
              ...optional("active", input.active),
            },
          },
          (value) => rateOf(value, "save_rental_rate"),
        ),
      );
    },
    rates: (list = {}) =>
      tenant().andThen((organizationId) =>
        call(
          "list_rental_rates",
          {
            tenant: organizationId,
            asset_id: list.assetId ?? null,
            include_inactive: list.includeInactive ?? false,
          },
          (value) =>
            recordsOf(value, "list_rental_rates").map((row) =>
              rateOf(row, "list_rental_rates"),
            ),
        ),
      ),
    quote: (input) =>
      tenant().andThen((organizationId) =>
        call(
          "quote_rental",
          {
            tenant: organizationId,
            asset_id: input.assetId,
            starts_at: instantArg(input.startsAt),
            ends_at: instantArg(input.endsAt),
            rate_id: input.rateId ?? null,
          },
          quoteOf,
        ),
      ),
    available: (input) =>
      tenant().andThen((organizationId) =>
        call(
          "list_available_rental_assets",
          {
            tenant: organizationId,
            kind: input.kind ?? null,
            starts_at: instantArg(input.startsAt),
            ends_at: instantArg(input.endsAt),
            page_size: input.pageSize ?? null,
          },
          (value) =>
            recordsOf(value, "list_available_rental_assets").map((row) => ({
              id: textOf(row["id"]),
              name: textOf(row["name"]),
              kind: textOf(row["kind"]),
            })),
        ),
      ),
    create: (input) => {
      if (
        input.unitPrice !== undefined &&
        input.deposit !== undefined &&
        input.unitPrice.currency !== input.deposit.currency
      ) {
        return mismatch("the deposit is in the price's currency");
      }

      return fields
        .args(input.fields)
        .andThen((checked) =>
          tenant().andThen((organizationId) =>
            call(
              "create_rental",
              {
                tenant: organizationId,
                asset_id: input.assetId,
                party_type: input.party.type,
                party_id: input.party.id,
                starts_at: instantArg(input.startsAt),
                ends_at: instantArg(input.endsAt),
                options: {
                  ...optional("rateId", input.rateId),
                  ...optional(
                    "unitPrice",
                    optionalAmountText(input.unitPrice) ?? undefined,
                  ),
                  ...optional(
                    "deposit",
                    optionalAmountText(input.deposit) ?? undefined,
                  ),
                  ...optional("turnoverMinutes", input.turnoverMinutes),
                  ...optional("quote", input.quote),
                  ...optional("billingInterval", input.billingInterval),
                  ...optional("billingAnchor", input.billingAnchor?.toString()),
                  ...optional("title", input.title),
                  ...optional("metadata", input.metadata),
                },
                ...(checked === undefined ? {} : { fields: checked }),
              },
              rental("create_rental"),
            ).andThen(fields.row),
          ),
        );
    },
    block: (input) =>
      tenant().andThen((organizationId) =>
        call(
          "block_rental_asset",
          {
            tenant: organizationId,
            asset_id: input.assetId,
            starts_at: instantArg(input.startsAt),
            ends_at: instantArg(input.endsAt),
            reason: input.reason ?? null,
          },
          rental("block_rental_asset"),
        ).andThen(fields.row),
      ),
    confirm: (rentalId) =>
      call(
        "confirm_rental",
        { rental_id: rentalId },
        rental("confirm_rental"),
      ).andThen(fields.row),
    extend: ({ rentalId, endsAt }) =>
      call(
        "extend_rental",
        { rental_id: rentalId, ends_at: instantArg(endsAt) },
        rental("extend_rental"),
      ).andThen(fields.row),
    checkOut: ({ rentalId, handover = {} }) =>
      call(
        "check_out_rental",
        {
          rental_id: rentalId,
          handover: {
            ...optional("at", instantArg(handover.at) ?? undefined),
            ...optional("meter", handover.meter),
            ...optional("fuel", handover.fuel),
            ...optional("notes", handover.notes),
          },
        },
        rental("check_out_rental"),
      ).andThen(fields.row),
    checkIn: ({ rentalId, handover = {} }) =>
      call(
        "check_in_rental",
        {
          rental_id: rentalId,
          handover: {
            ...optional("at", instantArg(handover.at) ?? undefined),
            ...optional("meter", handover.meter),
            ...optional("fuel", handover.fuel),
            ...optional("notes", handover.notes),
            ...optional(
              "damages",
              handover.damages?.map((damage) => ({
                description: damage.description,
                amount: amountText(damage.amount),
              })),
            ),
          },
        },
        rental("check_in_rental"),
      ).andThen(fields.row),
    addLine: ({ rentalId, line }) =>
      call(
        "add_rental_line",
        {
          rental_id: rentalId,
          kind: line.kind,
          description: line.description,
          quantity: line.quantity ?? 1,
          unit_price: amountText(line.unitPrice),
        },
        (value) => lineOf(value, "add_rental_line"),
      ),
    close: ({ rentalId, applyDeposit }) =>
      call(
        "close_rental",
        { rental_id: rentalId, apply_deposit: applyDeposit ?? true },
        rental("close_rental"),
      ).andThen(fields.row),
    cancel: ({ rentalId, reason, fee }) =>
      call(
        "cancel_rental",
        {
          rental_id: rentalId,
          reason: reason ?? null,
          fee: fee ? amountText(fee) : "0",
        },
        rental("cancel_rental"),
      ).andThen(fields.row),
    recordPayment: ({ rentalId, payment }) =>
      call(
        "record_rental_payment",
        {
          rental_id: rentalId,
          amount: amountText(payment.amount),
          paid_at: instantArg(payment.paidAt) ?? null,
          reference: payment.reference ?? null,
        },
        (value) => {
          const row = recordOf(value, "record_rental_payment");

          return {
            transactionId: textOf(row["transactionId"]),
            rentalId: textOf(row["rentalId"]),
            amount: moneyOf(row["amount"], row["currency"], "amount"),
            balanceDue: moneyOf(
              row["balanceDue"],
              row["currency"],
              "balanceDue",
            ),
          };
        },
      ),
    get: (rentalId) =>
      call("get_rental", { rental_id: rentalId }, rental("get_rental")).andThen(
        fields.row,
      ),
    list: (list = {}) =>
      tenant().andThen((organizationId) =>
        call(
          "list_rentals",
          {
            tenant: organizationId,
            filters: {
              ...optional("status", list.status),
              ...optional("kind", list.kind),
              ...optional("assetId", list.assetId),
              ...(list.party === undefined
                ? {}
                : { partyType: list.party.type, partyId: list.party.id }),
              ...optional("from", instantArg(list.from) ?? undefined),
              ...optional("to", instantArg(list.to) ?? undefined),
              ...optional("limit", list.pageSize),
            },
          },
          (value) =>
            recordsOf(value, "list_rentals").map(rental("list_rentals")),
        ).andThen(fields.rows),
      ),
    rentalPage: (page = {}) =>
      rentals
        .page(page)
        .andThen((read) =>
          fields.rows(read.items).map((items) => ({ ...read, items })),
        ),
    rentalFacets: rentals.facets,
    rentalCount: rentals.count,
    lines: (rentalId) =>
      call("list_rental_lines", { rental_id: rentalId }, (value) =>
        recordsOf(value, "list_rental_lines").map((row) =>
          lineOf(row, "list_rental_lines"),
        ),
      ),
    bill: (run = {}) =>
      tenant().andThen((organizationId) =>
        call(
          "run_rental_billing",
          {
            tenant: organizationId,
            as_of: run.asOf?.toString() ?? null,
            pro_forma: run.proForma ?? false,
            only_rental: run.rentalId ?? null,
          },
          billingRunOf,
        ),
      ),
    periods: (rentalId) =>
      call("list_rental_periods", { rental_id: rentalId }, (value) =>
        recordsOf(value, "list_rental_periods").map((row) =>
          periodOf(row, "list_rental_periods"),
        ),
      ),
  };

  return withBlockHooks(client, options.hooks, {
    block: "rentals",
    ...(options.logger ? { logger: options.logger } : {}),
  });
}
