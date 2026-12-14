import type { BlockCall } from "../../core/block-helpers.ts";
import type { AsyncResult } from "../../core/result.ts";
import type {
  IcpCorrection,
  IcpKind,
  IcpListing,
  NlVatReturn,
  VatCorrection,
} from "./nl-vat.ts";
import type {
  VatSubmission,
  VatSubmissionKind,
  VatSubmissionPayload,
  VatSubmissionStatus,
} from "./vat-submission.ts";

import { plainDateOf } from "../../core/block-helpers.ts";
import { dbError } from "../../core/errors.ts";
import { AsyncResult as Async } from "../../core/result.ts";
import {
  enumOrThrow,
  isRecord,
  optionalInstant,
  optionalText,
  recordOf,
  recordsOf,
  requiredInstant,
  textOf,
} from "../shared.ts";
import { icpCorrection, NL_VAT_RUBRIEKEN, vatCorrection } from "./nl-vat.ts";
import { vatSubmissionOf } from "./vat-submission.ts";

const KINDS: readonly VatSubmissionKind[] = ["vat-return", "icp"];

const STATUSES: readonly VatSubmissionStatus[] = [
  "pending",
  "accepted",
  "rejected",
];

/** A VAT return or ICP listing as filed with the tax authority. */
export interface VatFiling {
  readonly id: string;
  readonly organizationId: string;
  readonly legalEntityId?: string;
  readonly kind: VatSubmissionKind;
  readonly periodStart: Temporal.PlainDate;
  readonly periodEnd: Temporal.PlainDate;
  /**
   * 1 for the first filing of the period and kind, then 2 for the first
   * supplement.
   */
  readonly sequence: number;
  readonly label: string;
  readonly currency: string;
  readonly status: VatSubmissionStatus;
  /** The transport's reference of the submission. */
  readonly reference?: string;
  /** The figures as filed, for a `vat-return`. */
  readonly vatReturn?: NlVatReturn;
  /** The figures as filed, for an `icp`. */
  readonly icp?: IcpListing;
  /** True when an earlier filing of the period was not rejected. */
  readonly supplement?: boolean;
  readonly filedBy?: string;
  readonly filedAt: Temporal.Instant;
}

/** The period a filing or a correction is about. */
export interface VatPeriod {
  readonly since: Temporal.PlainDate | string;
  readonly until: Temporal.PlainDate | string;
  /** A label such as `2026-Q4`. Default: the two dates. */
  readonly label?: string;
}

export interface FileVatInput {
  readonly submission: VatSubmission;
  readonly kind: VatSubmissionKind;
  readonly taxpayer: { readonly vatNumber: string };
  readonly period: VatPeriod;
  readonly legalEntityId?: string;
  readonly currency: string;
  /** Required for `vat-return`. */
  readonly vatReturn?: NlVatReturn;
  /** Required for `icp`. */
  readonly icp?: IcpListing;
}

/** What a period stands at against what was filed. */
export interface VatCorrectionReport {
  /** The filing the figures are compared with; missing when never filed. */
  readonly filing?: VatFiling;
  readonly correction: VatCorrection;
}

export interface IcpCorrectionReport {
  readonly filing?: VatFiling;
  readonly correction: IcpCorrection;
}

/**
 * Filing a VAT return or ICP listing and finding out when the postings of a
 * filed period changed.
 */
export interface TaxVatFiling {
  /**
   * Sends the figures through the submission port, then records the answer as a
   * filing. A period that was filed before gets the next sequence and goes out
   * as a supplement. A rejected answer is recorded too, and does not count as
   * what the period stands at. Needs `tax.manage`.
   */
  fileVat(input: FileVatInput): AsyncResult<VatFiling>;
  /** Records a filing that was sent another way. Needs `tax.manage`. */
  recordVatFiling(input: {
    readonly kind: VatSubmissionKind;
    readonly period: VatPeriod;
    readonly legalEntityId?: string;
    readonly currency: string;
    readonly status?: VatSubmissionStatus;
    readonly reference?: string;
    readonly vatReturn?: NlVatReturn;
    readonly icp?: IcpListing;
  }): AsyncResult<VatFiling>;
  /** Filings, the latest period first and the highest sequence first. */
  vatFilings(options?: {
    readonly kind?: VatSubmissionKind;
    readonly legalEntityId?: string;
  }): AsyncResult<readonly VatFiling[]>;
  /**
   * Compares the VAT return the postings give now with the latest filing of the
   * period that was not rejected, per rubriek. When the period was never filed
   * there is nothing to correct.
   */
  vatCorrection(input: {
    readonly period: VatPeriod;
    readonly legalEntityId?: string;
    readonly current: NlVatReturn;
    /** Minor units. Default: 1000 euros. */
    readonly threshold?: bigint;
  }): AsyncResult<VatCorrectionReport>;
  /** The same for the ICP listing: changed, added and removed lines. */
  icpCorrection(input: {
    readonly period: VatPeriod;
    readonly legalEntityId?: string;
    readonly current: IcpListing;
  }): AsyncResult<IcpCorrectionReport>;
}

const dateText = (value: Temporal.PlainDate | string): string =>
  value.toString();

const amount = (value: unknown, field: string): bigint => {
  try {
    return BigInt(textOf(value));
  } catch {
    throw new TypeError(`a filing's ${field} is not a whole amount`);
  }
};

function encodeReturn(value: NlVatReturn): Record<string, unknown> {
  return {
    rubrieken: value.rubrieken.map((item) => ({
      rubriek: item.rubriek,
      base: item.base.toString(),
      ...(item.tax === undefined ? {} : { tax: item.tax.toString() }),
    })),
    owed: value.owed.toString(),
    deductible: value.deductible.toString(),
    subtotal: value.subtotal.toString(),
    smallBusinessReduction: value.smallBusinessReduction.toString(),
    priorEstimate: value.priorEstimate.toString(),
    currentEstimate: value.currentEstimate.toString(),
    payable: value.payable.toString(),
    unmapped: value.unmapped,
  };
}

function decodeReturn(value: unknown, fn: string): NlVatReturn {
  const row = recordOf(value, fn);

  return {
    rubrieken: recordsOf(row["rubrieken"], fn).map((item) => {
      const rubriek = enumOrThrow(
        item["rubriek"],
        NL_VAT_RUBRIEKEN,
        "VAT rubriek",
      );

      return item["tax"] === undefined
        ? { rubriek, base: amount(item["base"], "base") }
        : {
            rubriek,
            base: amount(item["base"], "base"),
            tax: amount(item["tax"], "tax"),
          };
    }),
    owed: amount(row["owed"], "owed"),
    deductible: amount(row["deductible"], "deductible"),
    subtotal: amount(row["subtotal"], "subtotal"),
    smallBusinessReduction: amount(
      row["smallBusinessReduction"],
      "smallBusinessReduction",
    ),
    priorEstimate: amount(row["priorEstimate"], "priorEstimate"),
    currentEstimate: amount(row["currentEstimate"], "currentEstimate"),
    payable: amount(row["payable"], "payable"),
    unmapped: Array.isArray(row["unmapped"]) ? row["unmapped"].map(String) : [],
  };
}

function encodeIcp(value: IcpListing): Record<string, unknown> {
  return {
    lines: value.lines.map((line) => ({
      ...line,
      amount: line.amount.toString(),
    })),
    total: value.total.toString(),
    issues: value.issues,
  };
}

const ISSUE_CODES = new Set([
  "TAX_ICP_VAT_NUMBER_MISSING",
  "TAX_ICP_VAT_NUMBER_INVALID",
  "TAX_ICP_COUNTRY_NETHERLANDS",
  "TAX_ICP_COUNTRY_NOT_EU",
  "TAX_ICP_TOTAL_DIFFERS_FROM_3B",
]);

function decodeIcp(value: unknown, fn: string): IcpListing {
  const row = recordOf(value, fn);

  return {
    lines: recordsOf(row["lines"], fn).map((line) => ({
      country: textOf(line["country"]),
      customerVatNumber: textOf(line["customerVatNumber"]),
      kind: enumOrThrow<IcpKind>(
        line["kind"],
        ["goods", "services"],
        "ICP kind",
      ),
      amount: amount(line["amount"], "amount"),
    })),
    total: amount(row["total"], "total"),
    issues: recordsOf(row["issues"] ?? [], fn).flatMap((issue) => {
      const code = textOf(issue["code"]);
      const vat = optionalText(issue["customerVatNumber"]);

      return ISSUE_CODES.has(code)
        ? [
            {
              // SAFETY: checked against the set of issue codes above.
              code: code as IcpListing["issues"][number]["code"],
              ...(vat ? { customerVatNumber: vat } : {}),
              message: textOf(issue["message"]),
            },
          ]
        : [];
    }),
  };
}

function filingOf(value: unknown, fn: string): VatFiling {
  const row = recordOf(value, fn);
  const payload = isRecord(row["payload"]) ? row["payload"] : {};
  const legalEntityId = optionalText(row["legalEntityId"]);
  const reference = optionalText(row["reference"]);
  const filedBy = optionalText(row["filedBy"]);
  const filedAt = optionalInstant(row["filedAt"]);

  return {
    id: textOf(row["id"]),
    organizationId: textOf(row["organizationId"]),
    kind: enumOrThrow(row["kind"], KINDS, "VAT filing kind"),
    periodStart: plainDateOf(row["periodStart"]),
    periodEnd: plainDateOf(row["periodEnd"]),
    sequence: Number(row["sequence"]),
    label: textOf(row["label"]),
    currency: textOf(row["currency"]),
    status: enumOrThrow(row["status"], STATUSES, "VAT filing status"),
    filedAt: filedAt ?? requiredInstant(row["filedAt"], "filedAt"),
    ...(legalEntityId ? { legalEntityId } : {}),
    ...(reference ? { reference } : {}),
    ...(filedBy ? { filedBy } : {}),
    ...(payload["vatReturn"] === undefined
      ? {}
      : { vatReturn: decodeReturn(payload["vatReturn"], fn) }),
    ...(payload["icp"] === undefined
      ? {}
      : { icp: decodeIcp(payload["icp"], fn) }),
    ...(typeof row["supplement"] === "boolean"
      ? { supplement: row["supplement"] }
      : {}),
  };
}

const missing = (kind: VatSubmissionKind): AsyncResult<never> =>
  Async.err(
    dbError("invalid_request", `a ${kind} filing carries its figures`, {
      hint: "TAX_VAT_FILING_FIGURES_MISSING",
    }),
  );

/** The latest filing of the period and kind that the authority did not reject. */
function baselineOf(
  filings: readonly VatFiling[],
  kind: VatSubmissionKind,
  period: VatPeriod,
  legalEntityId: string | undefined,
): VatFiling | undefined {
  return filings
    .filter(
      (filing) =>
        filing.kind === kind &&
        filing.status !== "rejected" &&
        filing.periodStart.toString() === dateText(period.since) &&
        filing.periodEnd.toString() === dateText(period.until) &&
        filing.legalEntityId === legalEntityId,
    )
    .toSorted((a, b) => b.sequence - a.sequence)[0];
}

export function taxVatFiling(
  call: BlockCall,
  tenant: () => AsyncResult<string>,
): TaxVatFiling {
  const list = (
    organizationId: string,
    kind: VatSubmissionKind | undefined,
    legalEntityId: string | undefined,
  ): AsyncResult<readonly VatFiling[]> =>
    call(
      "list_vat_filings",
      {
        tenant: organizationId,
        kind: kind ?? null,
        legal_entity_id: legalEntityId ?? null,
      },
      (value) =>
        recordsOf(value, "list_vat_filings").map((item) =>
          filingOf(item, "list_vat_filings"),
        ),
    );

  const record = (
    organizationId: string,
    input: Parameters<TaxVatFiling["recordVatFiling"]>[0],
  ): AsyncResult<VatFiling> => {
    const figures = input.kind === "vat-return" ? input.vatReturn : input.icp;

    if (figures === undefined) {
      return missing(input.kind);
    }

    const payload =
      input.kind === "vat-return" && input.vatReturn
        ? { vatReturn: encodeReturn(input.vatReturn) }
        : { icp: input.icp ? encodeIcp(input.icp) : {} };

    return call(
      "record_vat_filing",
      {
        tenant: organizationId,
        kind: input.kind,
        since: dateText(input.period.since),
        until: dateText(input.period.until),
        legal_entity_id: input.legalEntityId ?? null,
        label: input.period.label ?? null,
        currency: input.currency,
        payload,
        reference: input.reference ?? null,
        status: input.status ?? "pending",
      },
      (value) => filingOf(value, "record_vat_filing"),
    );
  };

  return {
    vatFilings: (options = {}) =>
      tenant().andThen((organizationId) =>
        list(organizationId, options.kind, options.legalEntityId),
      ),
    recordVatFiling: (input) =>
      tenant().andThen((organizationId) => record(organizationId, input)),
    fileVat: (input) => {
      const port = vatSubmissionOf(input.submission);

      if (
        (input.kind === "vat-return" ? input.vatReturn : input.icp) ===
        undefined
      ) {
        return missing(input.kind);
      }

      return tenant().andThen((organizationId) =>
        list(organizationId, input.kind, input.legalEntityId).andThen(
          (filings) => {
            const earlier = filings.filter(
              (filing) =>
                filing.periodStart.toString() ===
                  dateText(input.period.since) &&
                filing.periodEnd.toString() === dateText(input.period.until) &&
                filing.legalEntityId === input.legalEntityId,
            );

            const payload: VatSubmissionPayload = {
              kind: input.kind,
              taxpayer: input.taxpayer,
              period: {
                since: plainDateOf(dateText(input.period.since)),
                until: plainDateOf(dateText(input.period.until)),
                label:
                  input.period.label ??
                  `${dateText(input.period.since)}/${dateText(input.period.until)}`,
              },
              currency: input.currency,
              sequence:
                Math.max(0, ...earlier.map((item) => item.sequence)) + 1,
              supplement: earlier.some((item) => item.status !== "rejected"),
              vatReturn: input.vatReturn,
              icp: input.icp,
            };

            return port
              .submit(payload)
              .andThen((receipt) =>
                record(organizationId, {
                  kind: input.kind,
                  period: input.period,
                  currency: input.currency,
                  status: receipt.status,
                  reference: receipt.reference,
                  ...(input.legalEntityId
                    ? { legalEntityId: input.legalEntityId }
                    : {}),
                  ...(input.vatReturn ? { vatReturn: input.vatReturn } : {}),
                  ...(input.icp ? { icp: input.icp } : {}),
                }),
              );
          },
        ),
      );
    },
    vatCorrection: (input) =>
      tenant().andThen((organizationId) =>
        list(organizationId, "vat-return", input.legalEntityId).map(
          (filings) => {
            const filing = baselineOf(
              filings,
              "vat-return",
              input.period,
              input.legalEntityId,
            );

            return {
              ...(filing ? { filing } : {}),
              correction: vatCorrection({
                ...(filing?.vatReturn ? { filed: filing.vatReturn } : {}),
                current: input.current,
                ...(input.threshold === undefined
                  ? {}
                  : { threshold: input.threshold }),
              }),
            };
          },
        ),
      ),
    icpCorrection: (input) =>
      tenant().andThen((organizationId) =>
        list(organizationId, "icp", input.legalEntityId).map((filings) => {
          const filing = baselineOf(
            filings,
            "icp",
            input.period,
            input.legalEntityId,
          );

          return {
            ...(filing ? { filing } : {}),
            correction: icpCorrection({
              ...(filing?.icp ? { filed: filing.icp } : {}),
              current: input.current,
            }),
          };
        }),
      ),
  };
}
