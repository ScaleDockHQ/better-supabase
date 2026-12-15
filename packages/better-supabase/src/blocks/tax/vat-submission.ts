import type { AsyncResult } from "../../core/result.ts";
import type { IcpListing, NlVatReturn } from "./nl-vat.ts";

import { dbError } from "../../core/errors.ts";
import { portOf } from "../../core/port.ts";
import { AsyncResult as Async } from "../../core/result.ts";
import { temporal } from "../../core/temporal-required.ts";

/** What a submission reports. */
export type VatSubmissionKind = "vat-return" | "icp";

/**
 * A prepared VAT return or ICP listing, ready for a transport to send to the
 * tax authority. The port receives it complete: the figures, the period and
 * whether it replaces an earlier filing of the same period.
 */
export interface VatSubmissionPayload {
  readonly kind: VatSubmissionKind;
  readonly taxpayer: {
    /** The filer's VAT number, such as `NL123456789B01`. */
    readonly vatNumber: string;
  };
  readonly period: {
    readonly since: Temporal.PlainDate;
    readonly until: Temporal.PlainDate;
    /** A label such as `2026-Q4`. */
    readonly label: string;
  };
  readonly currency: string;
  /** 1 for the first filing of the period, then 2 for the first supplement. */
  readonly sequence: number;
  /** True when it replaces an earlier filing of the period (a suppletie). */
  readonly supplement: boolean;
  /** Set for `vat-return`. */
  readonly vatReturn?: NlVatReturn | undefined;
  /** Set for `icp`. */
  readonly icp?: IcpListing | undefined;
}

/** What the tax authority has answered so far. */
export type VatSubmissionStatus = "pending" | "accepted" | "rejected";

export interface VatSubmissionReceipt {
  /** The transport's reference, such as a Digipoort message id. */
  readonly reference: string;
  readonly status: VatSubmissionStatus;
  readonly submittedAt: Temporal.Instant;
  /** Findings and notes from the authority, in its words. */
  readonly messages: readonly string[];
}

/**
 * Sends a prepared payload to the tax authority. The port is the seam where an
 * SBR or Digipoort transport plugs in: better-supabase bundles no transport.
 * Versioned: a breaking change ships a new `apiVersion`.
 */
export interface VatSubmission {
  readonly apiVersion: 1;
  /** The transport's name, such as `digipoort-sbr`. */
  readonly name: string;
  /** Sends the payload. A rejection is a receipt with status `rejected`. */
  submit(payload: VatSubmissionPayload): AsyncResult<VatSubmissionReceipt>;
  /** Asks for the current answer to an earlier submission. */
  status(input: {
    readonly reference: string;
  }): AsyncResult<VatSubmissionReceipt>;
}

/** Checks the port's `apiVersion` before using it. */
export function vatSubmissionOf(port: VatSubmission): VatSubmission {
  portOf(`VAT submission "${port.name}"`, "VAT submission", port);

  return port;
}

/** A submission the in-memory port received. */
export interface MemoryVatSubmissionEntry {
  readonly reference: string;
  readonly payload: VatSubmissionPayload;
}

export interface SettleVatSubmissionInput {
  readonly reference: string;
  readonly status: VatSubmissionStatus;
  readonly messages?: readonly string[];
}

export interface MemoryVatSubmission extends VatSubmission {
  readonly submissions: readonly MemoryVatSubmissionEntry[];
  /** Sets the answer to an earlier submission, as the authority would later. */
  settle(input: SettleVatSubmissionInput): void;
}

/**
 * An in-memory `VatSubmission` for tests and local development. It keeps every
 * payload and answers with `answer` (default `accepted`). It refuses a payload
 * that lacks the figures of its kind.
 */
export function memoryVatSubmission(
  options: {
    readonly answer?: VatSubmissionStatus;
    readonly now?: () => Temporal.Instant;
  } = {},
): MemoryVatSubmission {
  const submissions: MemoryVatSubmissionEntry[] = [];
  const receipts = new Map<string, VatSubmissionReceipt>();
  const now = options.now ?? ((): Temporal.Instant => temporal().Now.instant());

  return {
    apiVersion: 1,
    name: "memory",
    submissions,
    submit(payload) {
      const figures =
        payload.kind === "vat-return" ? payload.vatReturn : payload.icp;

      if (figures === undefined) {
        return Async.err(
          dbError(
            "invalid_request",
            `a ${payload.kind} submission carries its figures`,
            { hint: "TAX_VAT_SUBMISSION_PAYLOAD_INCOMPLETE" },
          ),
        );
      }

      const reference = `memory-${submissions.length + 1}`;

      const receipt: VatSubmissionReceipt = {
        reference,
        status: options.answer ?? "accepted",
        submittedAt: now(),
        messages: [],
      };

      submissions.push({ reference, payload });
      receipts.set(reference, receipt);

      return Async.ok(receipt);
    },
    status({ reference }) {
      const receipt = receipts.get(reference);

      return receipt
        ? Async.ok(receipt)
        : Async.err(
            dbError("not_found", `no submission "${reference}"`, {
              hint: "TAX_VAT_SUBMISSION_NOT_FOUND",
            }),
          );
    },
    settle({ reference, status, messages = [] }) {
      const receipt = receipts.get(reference);

      if (receipt) {
        receipts.set(reference, { ...receipt, status, messages });
      }
    },
  };
}
