import type { Money } from "../../commerce/money.ts";

import { money } from "../../commerce/money.ts";

const BPS = 10_000n;

const halfUp = (numerator: bigint, denominator: bigint): bigint =>
  (numerator * 2n + denominator) / (denominator * 2n);

/** How VAT divides over the G account and the free account. */
export type GAccountVat = "g" | "proportional" | "free";

/** The part of the invoice that goes to the blocked account. */
export type GAccountShare =
  | {
      /** A share of the net amount in basis points, 0 to 10,000. */
      readonly bps: number;
    }
  | {
      /** The net amount, such as the wage costs the contract names. */
      readonly amount: Money;
    };

/** What `splitForGAccount` takes. */
export interface GAccountSplitInput {
  /** The invoice total before VAT. */
  readonly net: Money;
  /** The VAT on the invoice. */
  readonly vat: Money;
  readonly share: GAccountShare;
  /**
   * Where the VAT is paid: `g` (all of it to the G account, the usual choice
   * because it takes the chain liability for VAT away too, and the default),
   * `proportional` (in the ratio of the shares) or `free`.
   */
  readonly vatOn?: GAccountVat;
}

/** An invoice split into the G account payment and the free payment. */
export interface GAccountSplit {
  readonly gNet: Money;
  readonly gVat: Money;
  /** What the payer pays into the supplier's blocked (G) account. */
  readonly gAccount: Money;
  readonly freeNet: Money;
  readonly freeVat: Money;
  /** What the payer pays into the supplier's free account. */
  readonly free: Money;
  /** `gAccount` plus `free`: the invoice total. */
  readonly total: Money;
}

/**
 * Splits an invoice for the Dutch G account (geblokkeerde rekening): the share
 * the payer pays into the supplier's blocked account, which only pays wage tax,
 * social premiums and VAT, and the rest. The parts always add up to the invoice
 * total. Throws a `RangeError` for a share outside the invoice, or amounts in
 * two currencies.
 */
export function splitForGAccount(input: GAccountSplitInput): GAccountSplit {
  const { net, vat } = input;
  const currency = net.currency;

  if (vat.currency !== currency) {
    throw new RangeError("net and vat must be in the same currency");
  }

  let gNet: bigint;

  if ("bps" in input.share) {
    const bps = input.share.bps;

    if (!Number.isInteger(bps) || bps < 0 || bps > 10_000) {
      throw new RangeError(
        "The share is a whole number of basis points, 0 to 10000",
      );
    }

    gNet = halfUp(net.amount * BigInt(bps), BPS);
  } else {
    if (input.share.amount.currency !== currency) {
      throw new RangeError("The share must be in the invoice currency");
    }

    gNet = input.share.amount.amount;
  }

  if (gNet < 0n || gNet > net.amount) {
    throw new RangeError("The share must be between zero and the net amount");
  }

  const mode = input.vatOn ?? "g";
  let gVat: bigint;

  switch (mode) {
    case "g": {
      gVat = vat.amount;
      break;
    }

    case "free": {
      gVat = 0n;
      break;
    }

    case "proportional": {
      gVat = net.amount === 0n ? 0n : halfUp(vat.amount * gNet, net.amount);
      break;
    }

    default: {
      const never: never = mode;

      throw new RangeError(`unknown VAT mode ${String(never)}`);
    }
  }

  const freeNet = net.amount - gNet;
  const freeVat = vat.amount - gVat;

  return {
    gNet: money(gNet, currency),
    gVat: money(gVat, currency),
    gAccount: money(gNet + gVat, currency),
    freeNet: money(freeNet, currency),
    freeVat: money(freeVat, currency),
    free: money(freeNet + freeVat, currency),
    total: money(net.amount + vat.amount, currency),
  };
}

/** The minutes of one man-day. */
export const MAN_DAY_MINUTES = 480;

/** One person's time on one day at a construction project. */
export interface ManDayEntry {
  readonly workerId: string;
  readonly workerName: string;
  /** Who employs the worker: the contractor or a subcontractor. */
  readonly employer: string;
  readonly date: Temporal.PlainDate;
  /** Minutes worked that day, 1 to 1,440. */
  readonly minutes: number;
  /** When the worker's identity document was checked. */
  readonly idVerifiedOn?: Temporal.PlainDate;
}

/** One worker's week in a man-day statement. */
export interface ManDayWorker {
  readonly workerId: string;
  readonly workerName: string;
  readonly employer: string;
  /** Days with time on them. */
  readonly days: number;
  readonly minutes: number;
  /** `minutes` over a man-day of eight hours, to two decimals. */
  readonly manDays: number;
  readonly idVerifiedOn?: Temporal.PlainDate;
}

/** One week (Monday to Sunday) of a man-day statement. */
export interface ManDayWeek {
  /** The Monday. */
  readonly weekOf: Temporal.PlainDate;
  readonly workers: readonly ManDayWorker[];
}

export interface ManDayWarning {
  readonly code: "id_not_verified";
  readonly workerId: string;
  readonly message: string;
}

/** The man-day statement (mandagenstaat) of a project. */
export interface ManDayStatement {
  readonly project: string;
  readonly weeks: readonly ManDayWeek[];
  readonly totalMinutes: number;
  readonly totalManDays: number;
  readonly warnings: readonly ManDayWarning[];
}

const manDays = (minutes: number): number =>
  Math.round((minutes * 100) / MAN_DAY_MINUTES) / 100;

interface WorkerAccumulator {
  readonly entry: ManDayEntry;
  minutes: number;
  readonly days: Set<string>;
  idVerifiedOn: Temporal.PlainDate | undefined;
}

interface WeekAccumulator {
  readonly weekOf: Temporal.PlainDate;
  readonly workers: Map<string, WorkerAccumulator>;
}

/**
 * Builds the man-day statement (mandagenstaat) a main contractor keeps under
 * the Dutch chain liability rules (WKA): who worked on the project, for which
 * employer, on which days and for how long, per week and worker, with a warning
 * for each worker whose identity check is not on record. Entries for the same
 * worker and day add up. Throws a `RangeError` for minutes that are not a whole
 * number from 1 to 1,440.
 */
export function manDayStatement(input: {
  readonly project: string;
  readonly entries: readonly ManDayEntry[];
}): ManDayStatement {
  const weeks = new Map<string, WeekAccumulator>();

  for (const entry of input.entries) {
    if (
      !Number.isInteger(entry.minutes) ||
      entry.minutes < 1 ||
      entry.minutes > 1440
    ) {
      throw new RangeError(
        `${entry.workerName} on ${entry.date.toString()}: minutes must be a whole number from 1 to 1440`,
      );
    }

    const monday = entry.date.subtract({ days: entry.date.dayOfWeek - 1 });
    const key = monday.toString();

    const week: WeekAccumulator = weeks.get(key) ?? {
      weekOf: monday,
      workers: new Map<string, WorkerAccumulator>(),
    };

    weeks.set(key, week);

    const workerKey = `${entry.employer}\u0000${entry.workerId}`;

    const worker: WorkerAccumulator = week.workers.get(workerKey) ?? {
      entry,
      minutes: 0,
      days: new Set<string>(),
      idVerifiedOn: undefined,
    };

    worker.minutes += entry.minutes;
    worker.days.add(entry.date.toString());
    worker.idVerifiedOn ??= entry.idVerifiedOn;
    week.workers.set(workerKey, worker);
  }

  const warned = new Map<string, ManDayWarning>();
  let totalMinutes = 0;

  const ordered = [...weeks.values()].toSorted((a, b) =>
    a.weekOf.toString().localeCompare(b.weekOf.toString()),
  );

  const result = ordered.map((week): ManDayWeek => {
    const workers = [...week.workers.values()].map((worker): ManDayWorker => {
      totalMinutes += worker.minutes;

      if (worker.idVerifiedOn === undefined) {
        warned.set(worker.entry.workerId, {
          code: "id_not_verified",
          workerId: worker.entry.workerId,
          message: `${worker.entry.workerName} has no identity check on record`,
        });
      }

      return {
        workerId: worker.entry.workerId,
        workerName: worker.entry.workerName,
        employer: worker.entry.employer,
        days: worker.days.size,
        minutes: worker.minutes,
        manDays: manDays(worker.minutes),
        ...(worker.idVerifiedOn === undefined
          ? {}
          : { idVerifiedOn: worker.idVerifiedOn }),
      };
    });

    return { weekOf: week.weekOf, workers };
  });

  return {
    project: input.project,
    weeks: result,
    totalMinutes,
    totalManDays: manDays(totalMinutes),
    warnings: [...warned.values()],
  };
}

/** What `constructionReverseCharge` takes. */
export interface ConstructionReverseChargeInput {
  /** ISO 3166-1 alpha-2 of the supplier's country. */
  readonly supplierCountry: string;
  readonly buyerCountry: string;
  /** The buyer's VAT number, such as `NL123456789B01`. */
  readonly buyerVatId?: string | undefined;
  /**
   * The buyer is a main contractor or a subcontractor itself (an entrepreneur
   * who builds), not an end customer.
   */
  readonly buyerIsContractor: boolean;
  /** The supplier works as a subcontractor, for this buyer. */
  readonly subcontracted: boolean;
}

export type ReverseChargeRefusal =
  | "NOT_SUBCONTRACTED"
  | "BUYER_NOT_CONTRACTOR"
  | "NOT_DOMESTIC"
  | "BUYER_VAT_ID_MISSING";

/** Whether the Dutch construction reverse charge applies, and the invoice text. */
export type ConstructionReverseCharge =
  | {
      readonly applies: true;
      /** The UNCL 5305 category for the line (`AE`) and its rate. */
      readonly category: "AE";
      readonly rateBps: 0;
      /**
       * The mandatory invoice text (art. 35a Wet OB), with the buyer's VAT
       * number.
       */
      readonly text: string;
      readonly textEn: string;
      /** The exemption reason for the e-invoice (BT-120, BT-121). */
      readonly exemption: { readonly code: string; readonly reason: string };
    }
  | { readonly applies: false; readonly reason: ReverseChargeRefusal };

const NL_VAT_ID = /^NL\d{9}B\d{2}$/;

/**
 * Decides whether a construction invoice uses the Dutch reverse charge
 * (verlegde btw, art. 12 lid 3 Wet OB): a subcontractor invoicing a main
 * contractor, both in the Netherlands, with the buyer's VAT number on the
 * invoice. When it applies, the invoice charges no VAT and states the text "BTW
 * verlegd" with the buyer's VAT number. It is a check on the facts you pass,
 * not tax advice.
 */
export function constructionReverseCharge(
  input: ConstructionReverseChargeInput,
): ConstructionReverseCharge {
  if (!input.subcontracted) {
    return { applies: false, reason: "NOT_SUBCONTRACTED" };
  }

  if (!input.buyerIsContractor) {
    return { applies: false, reason: "BUYER_NOT_CONTRACTOR" };
  }

  if (input.supplierCountry !== "NL" || input.buyerCountry !== "NL") {
    return { applies: false, reason: "NOT_DOMESTIC" };
  }

  const vatId = input.buyerVatId?.replaceAll(/[\s.]/g, "").toUpperCase();

  if (vatId === undefined || !NL_VAT_ID.test(vatId)) {
    return { applies: false, reason: "BUYER_VAT_ID_MISSING" };
  }

  return {
    applies: true,
    category: "AE",
    rateBps: 0,
    text: `BTW verlegd naar ${vatId}`,
    textEn: `VAT reverse charged to ${vatId}`,
    exemption: { code: "VATEX-EU-AE", reason: "Reverse charge" },
  };
}
