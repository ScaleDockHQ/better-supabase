/**
 * The Dutch VAT return (omzetbelasting, rubrieken 1a to 5g) and the
 * intra-community sales list (ICP, opgaaf intracommunautaire prestaties), built
 * from the base and tax per return box that `accounting.taxReport` posts. Pure
 * functions: no database and no transport, so the same figures feed a
 * submission port, a docs page or a test.
 *
 * Tax codes name the box their base and tax belong in with `returnBoxes`, using
 * the form's own labels (`1a`, `4b`, `5b`). A box this module does not know is
 * returned in `unmapped` instead of being dropped.
 */

/** The rubrieken that carry a turnover or a tax amount from the codes. */
export const NL_VAT_RUBRIEKEN = [
  "1a",
  "1b",
  "1c",
  "1d",
  "1e",
  "2a",
  "3a",
  "3b",
  "3c",
  "4a",
  "4b",
] as const;

export type NlVatRubriek = (typeof NL_VAT_RUBRIEKEN)[number];

/** Which amounts a rubriek reports: 1e and 3a to 3c have no tax amount. */
const HAS_TAX: Readonly<Record<NlVatRubriek, boolean>> = {
  "1a": true,
  "1b": true,
  "1c": true,
  "1d": true,
  "1e": false,
  "2a": true,
  "3a": false,
  "3b": false,
  "3c": false,
  "4a": true,
  "4b": true,
};

/** The totals of the form: 5a to 5g, all tax amounts. */
export const NL_VAT_TOTALS = [
  "5a",
  "5b",
  "5c",
  "5d",
  "5e",
  "5f",
  "5g",
] as const;

export type NlVatTotal = (typeof NL_VAT_TOTALS)[number];

/** One box of the tax report: base and tax in minor units. */
export interface VatBoxTotal {
  readonly box: string;
  readonly base: bigint;
  readonly tax: bigint;
}

export interface NlVatRubriekAmounts {
  readonly rubriek: NlVatRubriek;
  /** The turnover, in minor units rounded down to whole euros. */
  readonly base: bigint;
  /** The tax in minor units. Missing for the rubrieken the form has no tax for. */
  readonly tax?: bigint;
}

export interface NlVatReturn {
  readonly rubrieken: readonly NlVatRubriekAmounts[];
  /** 5a, the tax owed: the tax of 1a to 1d, 2a, 4a and 4b. */
  readonly owed: bigint;
  /** 5b, the deductible input tax. */
  readonly deductible: bigint;
  /** 5c, 5a less 5b. */
  readonly subtotal: bigint;
  /** 5d, the reduction under the small business scheme. */
  readonly smallBusinessReduction: bigint;
  /** 5e, the estimate of the previous return. */
  readonly priorEstimate: bigint;
  /** 5f, the estimate of this return. */
  readonly currentEstimate: bigint;
  /** 5g, positive is to pay and negative is to reclaim. */
  readonly payable: bigint;
  /** Boxes the codes named that the form does not have. */
  readonly unmapped: readonly string[];
}

export interface NlVatReturnInput {
  readonly boxes: readonly VatBoxTotal[];
  /** 5d, as a positive amount. Default 0. */
  readonly smallBusinessReduction?: bigint;
  /** 5e, as a positive amount owed. Default 0. */
  readonly priorEstimate?: bigint;
  /** 5f, as a positive amount owed. Default 0. */
  readonly currentEstimate?: bigint;
  /** Keep the turnover in cents instead of whole euros. Default `false`. */
  readonly keepCents?: boolean;
}

const CENTS = 100n;

/** Rounds toward minus infinity to whole euros, as the form asks for turnover. */
function wholeEuros(amount: bigint): bigint {
  return amount - (((amount % CENTS) + CENTS) % CENTS);
}

const RUBRIEK_NAMES: readonly string[] = NL_VAT_RUBRIEKEN;

const isRubriek = (value: string): value is NlVatRubriek =>
  RUBRIEK_NAMES.includes(value);

/**
 * Builds the return from the tax report's boxes. Box `5b` takes its tax as the
 * deductible input tax. 5g is 5c less 5d and 5e, plus 5f.
 */
export function nlVatReturn(input: NlVatReturnInput): NlVatReturn {
  const base = new Map<NlVatRubriek, bigint>();
  const tax = new Map<NlVatRubriek, bigint>();
  const unmapped: string[] = [];
  let deductible = 0n;

  for (const item of input.boxes) {
    const key = item.box.trim().toLowerCase();

    if (key === "5b") {
      deductible += item.tax;
    } else if (isRubriek(key)) {
      base.set(key, (base.get(key) ?? 0n) + item.base);
      tax.set(key, (tax.get(key) ?? 0n) + item.tax);
    } else if (!unmapped.includes(item.box)) {
      unmapped.push(item.box);
    }
  }

  const round = (amount: bigint): bigint =>
    input.keepCents ? amount : wholeEuros(amount);

  const rubrieken = NL_VAT_RUBRIEKEN.map((rubriek): NlVatRubriekAmounts => {
    const amount = round(base.get(rubriek) ?? 0n);

    return HAS_TAX[rubriek]
      ? { rubriek, base: amount, tax: tax.get(rubriek) ?? 0n }
      : { rubriek, base: amount };
  });

  const owed = rubrieken.reduce((sum, item) => sum + (item.tax ?? 0n), 0n);
  const subtotal = owed - deductible;
  const smallBusinessReduction = input.smallBusinessReduction ?? 0n;
  const priorEstimate = input.priorEstimate ?? 0n;
  const currentEstimate = input.currentEstimate ?? 0n;

  return {
    rubrieken,
    owed,
    deductible,
    subtotal,
    smallBusinessReduction,
    priorEstimate,
    currentEstimate,
    payable:
      subtotal - smallBusinessReduction - priorEstimate + currentEstimate,
    unmapped,
  };
}

/** The figure of a rubriek or total, to compare two returns. */
function figures(
  result: NlVatReturn,
): readonly (readonly [NlVatRubriek | NlVatTotal, "base" | "tax", bigint])[] {
  return [
    ...result.rubrieken.flatMap((item) => {
      const rows: (readonly [NlVatRubriek, "base" | "tax", bigint])[] = [
        [item.rubriek, "base", item.base],
      ];

      if (item.tax !== undefined) {
        rows.push([item.rubriek, "tax", item.tax]);
      }

      return rows;
    }),
    ["5a", "tax", result.owed],
    ["5b", "tax", result.deductible],
    ["5c", "tax", result.subtotal],
    ["5d", "tax", result.smallBusinessReduction],
    ["5e", "tax", result.priorEstimate],
    ["5f", "tax", result.currentEstimate],
    ["5g", "tax", result.payable],
  ];
}

export interface VatBoxDifference {
  readonly rubriek: NlVatRubriek | NlVatTotal;
  readonly field: "base" | "tax";
  readonly filed: bigint;
  readonly current: bigint;
  /** `current` less `filed`. */
  readonly difference: bigint;
}

export interface VatCorrection {
  /** Every figure of the form that differs from what was filed. */
  readonly differences: readonly VatBoxDifference[];
  /** `current` less `filed` for 5g: what the correction adds to the tax to pay. */
  readonly netDifference: bigint;
  readonly changed: boolean;
  /**
   * Whether the net difference passes the threshold, so a supplementary return
   * (suppletieaangifte) is due. Under it the difference can go into the next
   * regular return.
   */
  readonly supplementRequired: boolean;
}

/**
 * The reporting threshold of a supplementary return, in minor units: net
 * corrections of 1000 euros or less need no separate return.
 */
export const NL_VAT_SUPPLEMENT_THRESHOLD = 100_000n;

/**
 * Compares the figures of a period as filed with the figures the postings give
 * now, per rubriek. Without `filed` the period was never filed and there is
 * nothing to correct.
 */
export function vatCorrection(input: {
  readonly filed?: NlVatReturn;
  readonly current: NlVatReturn;
  /** Default `NL_VAT_SUPPLEMENT_THRESHOLD`. */
  readonly threshold?: bigint;
}): VatCorrection {
  if (!input.filed) {
    return {
      differences: [],
      netDifference: 0n,
      changed: false,
      supplementRequired: false,
    };
  }

  const before = figures(input.filed);
  const now = figures(input.current);
  const differences: VatBoxDifference[] = [];

  for (const [index, [rubriek, field, current]] of now.entries()) {
    const filed = before[index]?.[2] ?? 0n;

    if (filed !== current) {
      differences.push({
        rubriek,
        field,
        filed,
        current,
        difference: current - filed,
      });
    }
  }

  const netDifference = input.current.payable - input.filed.payable;
  const threshold = input.threshold ?? NL_VAT_SUPPLEMENT_THRESHOLD;
  const size = netDifference < 0n ? -netDifference : netDifference;

  return {
    differences,
    netDifference,
    changed: differences.length > 0,
    supplementRequired: size > threshold,
  };
}

/** What an ICP line reports. */
export type IcpKind = "goods" | "services";

export interface IcpSourceLine {
  /**
   * The customer's VAT number, with or without spaces, starting with the
   * country.
   */
  readonly customerVatNumber?: string | undefined;
  readonly kind: IcpKind;
  /** The net amount in minor units. */
  readonly amount: bigint;
}

export interface IcpLine {
  readonly country: string;
  readonly customerVatNumber: string;
  readonly kind: IcpKind;
  /** Minor units, rounded down to whole euros. */
  readonly amount: bigint;
}

export type IcpIssueCode =
  | "TAX_ICP_VAT_NUMBER_MISSING"
  | "TAX_ICP_VAT_NUMBER_INVALID"
  | "TAX_ICP_COUNTRY_NETHERLANDS"
  | "TAX_ICP_COUNTRY_NOT_EU"
  | "TAX_ICP_TOTAL_DIFFERS_FROM_3B";

export interface IcpIssue {
  readonly code: IcpIssueCode;
  readonly customerVatNumber?: string;
  readonly message: string;
}

export interface IcpListing {
  readonly lines: readonly IcpLine[];
  readonly total: bigint;
  readonly issues: readonly IcpIssue[];
}

/** The VAT prefixes of the other EU member states (Greece uses `EL`). */
const EU_PREFIXES: ReadonlySet<string> = new Set([
  "AT",
  "BE",
  "BG",
  "CY",
  "CZ",
  "DE",
  "DK",
  "EE",
  "EL",
  "ES",
  "FI",
  "FR",
  "HR",
  "HU",
  "IE",
  "IT",
  "LT",
  "LU",
  "LV",
  "MT",
  "PL",
  "PT",
  "RO",
  "SE",
  "SI",
  "SK",
]);

const VAT_FORMAT = /^[A-Z]{2}[A-Z0-9]{2,12}$/;

/**
 * The intra-community sales list of a period: one line per customer VAT number
 * and kind, in whole euros. Lines the list cannot take, such as a missing or
 * Dutch VAT number, come back as issues and stay out of the lines. Northern
 * Ireland (`XI`) counts for goods only. Pass the return to compare the total
 * with rubriek 3b.
 */
export function icpListing(input: {
  readonly lines: readonly IcpSourceLine[];
  readonly vatReturn?: NlVatReturn;
}): IcpListing {
  const issues: IcpIssue[] = [];
  const sums = new Map<string, IcpLine>();

  for (const line of input.lines) {
    const vat = line.customerVatNumber?.replaceAll(/[\s.-]/g, "").toUpperCase();

    if (!vat) {
      issues.push({
        code: "TAX_ICP_VAT_NUMBER_MISSING",
        message: "an intra-EU sale needs the customer's VAT number",
      });
      continue;
    }

    const country = vat.slice(0, 2);

    if (!VAT_FORMAT.test(vat)) {
      issues.push({
        code: "TAX_ICP_VAT_NUMBER_INVALID",
        customerVatNumber: vat,
        message:
          "a VAT number starts with a country code and has 2 to 12 letters or digits",
      });
    } else if (country === "NL") {
      issues.push({
        code: "TAX_ICP_COUNTRY_NETHERLANDS",
        customerVatNumber: vat,
        message: "a Dutch VAT number does not belong on the ICP listing",
      });
    } else if (
      !EU_PREFIXES.has(country) &&
      !(country === "XI" && line.kind === "goods")
    ) {
      issues.push({
        code: "TAX_ICP_COUNTRY_NOT_EU",
        customerVatNumber: vat,
        message: "the VAT number's country is not an EU member state",
      });
    } else {
      const key = `${vat}|${line.kind}`;
      const known = sums.get(key);

      sums.set(key, {
        country: country === "EL" ? "EL" : country,
        customerVatNumber: vat,
        kind: line.kind,
        amount: (known?.amount ?? 0n) + line.amount,
      });
    }
  }

  const lines = [...sums.values()]
    .map((line) => ({ ...line, amount: wholeEuros(line.amount) }))
    .toSorted(
      (a, b) =>
        a.customerVatNumber.localeCompare(b.customerVatNumber) ||
        a.kind.localeCompare(b.kind),
    );

  const total = lines.reduce((sum, line) => sum + line.amount, 0n);

  const box3b = input.vatReturn?.rubrieken.find(
    (item) => item.rubriek === "3b",
  );

  if (box3b && box3b.base !== total) {
    issues.push({
      code: "TAX_ICP_TOTAL_DIFFERS_FROM_3B",
      message: `the listing adds up to ${total} but rubriek 3b of the return is ${box3b.base}`,
    });
  }

  return { lines, total, issues };
}

export interface IcpDifference {
  readonly customerVatNumber: string;
  readonly kind: IcpKind;
  readonly filed: bigint;
  readonly current: bigint;
  readonly difference: bigint;
}

export interface IcpCorrection {
  readonly differences: readonly IcpDifference[];
  readonly changed: boolean;
}

/**
 * The lines of an ICP listing that differ from what was filed: changed, added
 * (filed 0) and removed (current 0).
 */
export function icpCorrection(input: {
  readonly filed?: Pick<IcpListing, "lines">;
  readonly current: Pick<IcpListing, "lines">;
}): IcpCorrection {
  if (!input.filed) {
    return { differences: [], changed: false };
  }

  const amounts = (lines: readonly IcpLine[]): Map<string, IcpLine> =>
    new Map(
      lines.map((line) => [`${line.customerVatNumber}|${line.kind}`, line]),
    );

  const before = amounts(input.filed.lines);
  const now = amounts(input.current.lines);
  const differences: IcpDifference[] = [];

  for (const key of [
    ...new Set([...before.keys(), ...now.keys()]),
  ].toSorted()) {
    const filed = before.get(key)?.amount ?? 0n;
    const current = now.get(key)?.amount ?? 0n;
    const line = now.get(key) ?? before.get(key);

    if (line && filed !== current) {
      differences.push({
        customerVatNumber: line.customerVatNumber,
        kind: line.kind,
        filed,
        current,
        difference: current - filed,
      });
    }
  }

  return { differences, changed: differences.length > 0 };
}
