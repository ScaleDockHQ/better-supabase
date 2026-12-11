import type { Money } from "../../commerce/money.ts";

import { temporal } from "../../core/temporal-required.ts";
import { moneyOf } from "../money-codec.ts";
import { enumOrThrow, optionalText, recordOf, textOf } from "../shared.ts";

/** Where a coverage comes from. */
export type CoverageSource = "contract" | "warranty";

/** How a covered line is priced. */
export type CoveragePriceRule = "included" | "discount" | "rate";

/** A coverage is revised as a new version that must be approved. */
export type CoverageStatus = "draft" | "approved" | "active" | "retired";

/** The kinds of job line a coverage can cover. */
export type CoverageLine = "labour" | "parts" | "travel";

/** Why a job is or is not covered; creation is never blocked by it. */
export type EntitlementWarning =
  | "none"
  | "expired"
  | "outside_hours"
  | "not_covered";

const SOURCES = ["contract", "warranty"] as const;
const PRICE_RULES = ["included", "discount", "rate"] as const;
const STATUSES = ["draft", "approved", "active", "retired"] as const;
const WARNINGS = ["none", "expired", "outside_hours", "not_covered"] as const;

/** What a service agreement or warranty covers, as one version. */
export interface ContractCoverage {
  readonly id: string;
  readonly organizationId: string;
  /** Absent on a warranty. */
  readonly contractId?: string;
  readonly source: CoverageSource;
  /** The asset it covers; absent when it serves the contract's counterparty. */
  readonly assetId?: string;
  readonly label?: string;
  readonly coversLabour: boolean;
  readonly coversParts: boolean;
  readonly coversTravel: boolean;
  readonly priceRule: CoveragePriceRule;
  readonly discountBps?: number;
  /** The hourly rate of the `rate` price rule. */
  readonly rate?: Money;
  /** ISO weekdays, 1 is Monday; absent is every day. */
  readonly days?: readonly number[];
  /** `HH:MM:SS`; absent is all day. */
  readonly hoursFrom?: string;
  readonly hoursTo?: string;
  readonly timeZone: string;
  readonly slaPolicyId?: string;
  /** The lowest number wins when coverages overlap. */
  readonly priority: number;
  readonly startsOn?: Temporal.PlainDate;
  readonly endsOn?: Temporal.PlainDate;
  readonly version: number;
  readonly status: CoverageStatus;
}

export interface CoverageInput {
  readonly contractId?: string;
  readonly source?: CoverageSource;
  readonly assetId?: string;
  readonly label?: string;
  readonly coversLabour?: boolean;
  readonly coversParts?: boolean;
  readonly coversTravel?: boolean;
  readonly priceRule?: CoveragePriceRule;
  readonly discountBps?: number;
  readonly rate?: Money;
  readonly days?: readonly number[];
  readonly hoursFrom?: string;
  readonly hoursTo?: string;
  readonly timeZone?: string;
  readonly slaPolicyId?: string;
  /** Default 100 for a contract and 10 for a warranty. */
  readonly priority?: number;
  readonly startsOn?: Temporal.PlainDate;
  readonly endsOn?: Temporal.PlainDate;
}

/** The job to resolve coverage for. */
export interface EntitlementQuery {
  readonly organizationId: string;
  /** The customer, matched to a contract's counterparty. */
  readonly subject?: { readonly type: string; readonly id: string };
  readonly assetId?: string;
  /** Default: now. */
  readonly at?: Temporal.Instant;
  readonly line?: CoverageLine;
}

/** What `resolveEntitlement` answers. */
export interface Entitlement {
  readonly source: CoverageSource | "none";
  readonly coverageId?: string;
  readonly contractId?: string;
  readonly slaPolicyId?: string;
  readonly covered: boolean;
  readonly warning: EntitlementWarning;
  /** Which coverage won and why, or why none applies. */
  readonly reason: string;
  /** Other eligible coverages the winner outranked. */
  readonly outranked: readonly string[];
}

export interface EntitlementPriceQuery extends EntitlementQuery {
  readonly line: CoverageLine;
  /** The list price of the line, a unit price for labour. */
  readonly listPrice: Money;
  /** Waives or adds cost against the entitlement; needs `contracts.override`. */
  readonly override?: "covered" | "billable";
}

/** A job line priced against its entitlement. */
export interface EntitlementPrice {
  readonly price: Money;
  readonly listPrice: Money;
  readonly covered: boolean;
  readonly source: CoverageSource | "none";
  readonly coverageId?: string;
  readonly contractId?: string;
  readonly warning: EntitlementWarning;
  readonly reason: string;
  readonly overridden: boolean;
}

function date(value: unknown): Temporal.PlainDate | undefined {
  const text = optionalText(value);

  return text === undefined ? undefined : temporal().PlainDate.from(text);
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

/** A coverage row of the SQL module as a `ContractCoverage`. */
export function coverageOf(value: unknown, fn: string): ContractCoverage {
  const row = recordOf(value, fn);
  const rate = optionalText(row["rateAmount"]);
  const days = row["days"];
  const discount = row["discountBps"];

  return {
    id: textOf(row["id"]),
    organizationId: textOf(row["organizationId"]),
    source: enumOrThrow(row["source"], SOURCES, "coverage source"),
    coversLabour: row["coversLabour"] === true,
    coversParts: row["coversParts"] === true,
    coversTravel: row["coversTravel"] === true,
    priceRule: enumOrThrow(row["priceRule"], PRICE_RULES, "price rule"),
    timeZone: textOf(row["timeZone"]),
    priority: Number(row["priority"]),
    version: Number(row["version"]),
    status: enumOrThrow(row["status"], STATUSES, "coverage status"),
    ...optional("contractId", optionalText(row["contractId"])),
    ...optional("assetId", optionalText(row["assetId"])),
    ...optional("label", optionalText(row["label"])),
    ...optional(
      "discountBps",
      typeof discount === "number" ? discount : undefined,
    ),
    ...optional(
      "rate",
      rate === undefined
        ? undefined
        : moneyOf(rate, row["rateCurrency"], "coverage rate"),
    ),
    ...optional("days", Array.isArray(days) ? days.map(Number) : undefined),
    ...optional("hoursFrom", optionalText(row["hoursFrom"])),
    ...optional("hoursTo", optionalText(row["hoursTo"])),
    ...optional("slaPolicyId", optionalText(row["slaPolicyId"])),
    ...optional("startsOn", date(row["startsOn"])),
    ...optional("endsOn", date(row["endsOn"])),
  };
}

function outrankedOf(value: unknown): readonly string[] {
  return Array.isArray(value) ? value.map((id) => textOf(id)) : [];
}

/** An entitlement answer of the SQL module as an `Entitlement`. */
export function entitlementOf(value: unknown, fn: string): Entitlement {
  const row = recordOf(value, fn);
  const source = textOf(row["source"]);

  return {
    source: source === "none" ? "none" : enumOrThrow(source, SOURCES, "source"),
    covered: row["covered"] === true,
    warning: enumOrThrow(row["warning"], WARNINGS, "warning"),
    reason: textOf(row["reason"]),
    outranked: outrankedOf(row["outranked"]),
    ...optional("coverageId", optionalText(row["coverageId"])),
    ...optional("contractId", optionalText(row["contractId"])),
    ...optional("slaPolicyId", optionalText(row["slaPolicyId"])),
  };
}

/** A priced line of the SQL module as an `EntitlementPrice`. */
export function priceOf(
  value: unknown,
  fn: string,
  currency: string,
): EntitlementPrice {
  const row = recordOf(value, fn);
  const source = textOf(row["source"]);

  return {
    price: moneyOf(row["price"], currency, "price"),
    listPrice: moneyOf(row["listPrice"], currency, "list price"),
    covered: row["covered"] === true,
    source: source === "none" ? "none" : enumOrThrow(source, SOURCES, "source"),
    warning: enumOrThrow(row["warning"], WARNINGS, "warning"),
    reason: textOf(row["reason"]),
    overridden: row["overridden"] === true,
    ...optional("coverageId", optionalText(row["coverageId"])),
    ...optional("contractId", optionalText(row["contractId"])),
  };
}

/** The attrs object `save_contract_coverage` reads. */
export function coverageAttrs(input: CoverageInput): Record<string, unknown> {
  return {
    ...optional("contractId", input.contractId),
    ...optional("source", input.source),
    ...optional("assetId", input.assetId),
    ...optional("label", input.label),
    ...optional("coversLabour", input.coversLabour),
    ...optional("coversParts", input.coversParts),
    ...optional("coversTravel", input.coversTravel),
    ...optional("priceRule", input.priceRule),
    ...optional("discountBps", input.discountBps),
    ...optional("rateAmount", input.rate?.amount.toString()),
    ...optional("rateCurrency", input.rate?.currency),
    ...optional("days", input.days),
    ...optional("hoursFrom", input.hoursFrom),
    ...optional("hoursTo", input.hoursTo),
    ...optional("timeZone", input.timeZone),
    ...optional("slaPolicyId", input.slaPolicyId),
    ...optional("priority", input.priority),
    ...optional("startsOn", input.startsOn?.toString()),
    ...optional("endsOn", input.endsOn?.toString()),
  };
}
