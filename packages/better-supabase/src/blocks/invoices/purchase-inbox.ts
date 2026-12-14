import type { Money } from "../../commerce/money.ts";
import type { LineInput } from "../sales-lines.ts";
import type { InvoiceInput } from "./invoices.ts";

import { money } from "../../commerce/money.ts";
import { portOf } from "../../core/port.ts";

const encoder = new TextEncoder();

const hex = (bytes: ArrayBuffer): string =>
  [...new Uint8Array(bytes)]
    .map((byte) => byte.toString(16).padStart(2, "0"))
    .join("");

async function mac(secret: string, message: string): Promise<string> {
  const key = await crypto.subtle.importKey(
    "raw",
    encoder.encode(secret),
    { name: "HMAC", hash: "SHA-256" },
    false,
    ["sign"],
  );

  return hex(await crypto.subtle.sign("HMAC", key, encoder.encode(message)));
}

/** Where a purchase inbox lives and what signs its addresses. */
export interface InboxAddressOptions {
  /** The domain that receives the mail, such as `inbox.example.com`. */
  readonly domain: string;
  /** A secret only the app knows; it keeps addresses from being guessed. */
  readonly secret: string;
}

const UUID = /^[\da-f]{8}-[\da-f]{4}-[\da-f]{4}-[\da-f]{4}-[\da-f]{12}$/i;
const MAC_LENGTH = 10;

/**
 * The purchase inbox address of an organization: `bills-<organization id as 32
 * hex>-<check>@<domain>`. It is unique per organization, stable for a secret,
 * and carries a keyed check so a made-up address resolves to nothing. This only
 * builds the address; receiving mail on it is up to the app's mail provider.
 * Throws a `RangeError` for an id that is not a UUID.
 */
export async function inboxAddress(
  organizationId: string,
  options: InboxAddressOptions,
): Promise<string> {
  if (!UUID.test(organizationId)) {
    throw new RangeError("The organization id must be a UUID");
  }

  const id = organizationId.replaceAll("-", "").toLowerCase();
  const domain = options.domain.toLowerCase();

  const check = (await mac(options.secret, `inbox:${id}@${domain}`)).slice(
    0,
    MAC_LENGTH,
  );

  return `bills-${id}-${check}@${domain}`;
}

/**
 * The organization an inbox address belongs to, or `undefined` for an address
 * that is not one of ours. Reads `Name <address>` forms, ignores case and a
 * `+tag` in the local part, and checks the domain and the keyed check.
 */
export async function resolveInboxAddress(
  address: string,
  options: InboxAddressOptions,
): Promise<string | undefined> {
  const bare = (/<([^>]+)>/.exec(address)?.[1] ?? address).trim().toLowerCase();
  const at = bare.lastIndexOf("@");

  if (at < 1 || bare.slice(at + 1) !== options.domain.toLowerCase()) {
    return undefined;
  }

  const local = bare.slice(0, at).split("+")[0] ?? "";
  const match = /^bills-([\da-f]{32})-([\da-f]{10})$/.exec(local);

  if (match === null) {
    return undefined;
  }

  const [, id = "", check = ""] = match;

  const expected = (
    await mac(options.secret, `inbox:${id}@${options.domain.toLowerCase()}`)
  ).slice(0, MAC_LENGTH);

  // Compare every character so the time does not tell how many matched.
  const matches =
    check.length === expected.length &&
    check
      .split("")
      .reduce(
        (wrong, char, index) => wrong + (char === expected[index] ? 0 : 1),
        0,
      ) === 0;

  return matches
    ? `${id.slice(0, 8)}-${id.slice(8, 12)}-${id.slice(12, 16)}-${id.slice(16, 20)}-${id.slice(20)}`
    : undefined;
}

/** Where on the page a value was read, as fractions of the page (0 to 1). */
export interface OcrBox {
  readonly x: number;
  readonly y: number;
  readonly width: number;
  readonly height: number;
}

/** The source of an extracted value: the page, the box and the confidence. */
export interface OcrEvidence {
  /** The page, from 1. */
  readonly page: number;
  readonly box: OcrBox;
  /** 0 to 1. */
  readonly confidence: number;
  /** The text as printed, when it differs from the parsed value. */
  readonly text?: string;
}

/** A value an OCR engine read, with where it read it. */
export interface OcrField<T> {
  readonly value: T;
  readonly evidence: OcrEvidence;
}

/** One line the OCR engine read. */
export interface OcrLine {
  readonly description: OcrField<string>;
  readonly quantity?: OcrField<number>;
  readonly unitAmount: OcrField<Money>;
}

/** What an OCR engine extracted from a scanned or PDF purchase invoice. */
export interface OcrExtraction {
  readonly supplierName?: OcrField<string> | undefined;
  readonly supplierVatId?: OcrField<string> | undefined;
  /** The supplier's invoice number. */
  readonly identifier?: OcrField<string> | undefined;
  readonly issuedOn?: OcrField<Temporal.PlainDate> | undefined;
  readonly dueOn?: OcrField<Temporal.PlainDate> | undefined;
  /** The amount due, with VAT. */
  readonly total?: OcrField<Money> | undefined;
  readonly taxTotal?: OcrField<Money> | undefined;
  readonly lines?: readonly OcrLine[] | undefined;
}

/** A file handed to the OCR port. */
export interface OcrFile {
  readonly bytes: Uint8Array;
  readonly mimeType: string;
}

/** What `extract` gets: the file and who it is for. */
export interface OcrRequest {
  readonly file: OcrFile;
  readonly organizationId: string;
  readonly signal?: AbortSignal;
}

/**
 * Reads a purchase invoice from an image or PDF. Versioned: a breaking change
 * ships a new `apiVersion`. Implement it over an OCR service with `fetch`;
 * every field it returns must say where it read the value (`OcrEvidence`), and
 * `memoryOcr` stands in for tests.
 */
export interface PurchaseOcr {
  readonly apiVersion: 1;
  /** Identifies the engine in logs, such as `"textract"`. */
  readonly key: string;
  extract(request: OcrRequest): Promise<OcrExtraction>;
}

/** Checks an OCR port's contract version before the app uses it. */
export function purchaseOcrOf(ocr: PurchaseOcr): PurchaseOcr {
  portOf(`purchase OCR "${ocr.key}"`, "purchase OCR", ocr);

  return ocr;
}

/** An OCR port that returns `extraction` for every file, for tests. */
export function memoryOcr(extraction: OcrExtraction): PurchaseOcr {
  return {
    apiVersion: 1,
    key: "memory",
    extract: () => Promise.resolve(extraction),
  };
}

function checkEvidence(name: string, evidence: OcrEvidence): void {
  const { box } = evidence;

  const inside =
    box.x >= 0 &&
    box.y >= 0 &&
    box.width > 0 &&
    box.height > 0 &&
    box.x + box.width <= 1 + 1e-9 &&
    box.y + box.height <= 1 + 1e-9;

  if (!Number.isInteger(evidence.page) || evidence.page < 1) {
    throw new RangeError(`${name}: the evidence page starts at 1`);
  }

  if (!(evidence.confidence >= 0 && evidence.confidence <= 1)) {
    throw new RangeError(`${name}: the confidence is from 0 to 1`);
  }

  if (!inside) {
    throw new RangeError(`${name}: the box must lie inside the page`);
  }
}

/** A field the app should look at before it trusts the bill. */
export interface OcrReview {
  readonly field: string;
  readonly reason: "missing" | "low_confidence";
  readonly confidence?: number;
}

export interface OcrBillOptions {
  /** Fields read below this confidence are listed for review. Default 0.8. */
  readonly minConfidence?: number;
}

/** A draft purchase bill read from a document, with the evidence per field. */
export interface OcrBill {
  readonly input: InvoiceInput;
  readonly lines: readonly LineInput[];
  /** Where each value came from, by field (`lines.0.description` for a line). */
  readonly evidence: Readonly<Record<string, OcrEvidence>>;
  readonly review: readonly OcrReview[];
  /** The supplier as printed, to match against a company. */
  readonly supplier: { readonly name?: string; readonly vatId?: string };
}

const FIELDS = [
  "supplierName",
  "supplierVatId",
  "identifier",
  "issuedOn",
  "dueOn",
  "total",
  "taxTotal",
] as const;

const REQUIRED = new Set<string>([
  "supplierName",
  "identifier",
  "issuedOn",
  "total",
]);

/**
 * Turns an extraction into a draft purchase bill (`invoices.create` input and
 * lines) without losing where each value was read: `evidence` keeps the page,
 * box and confidence per field, and `review` lists the required fields that are
 * missing and every field below `minConfidence`. Without lines the bill gets
 * one line for the amount before VAT. Throws a `RangeError` for evidence that
 * is not a real page position.
 */
export function ocrBill(
  extraction: OcrExtraction,
  options: OcrBillOptions = {},
): OcrBill {
  const minConfidence = options.minConfidence ?? 0.8;
  const evidence: Record<string, OcrEvidence> = {};
  const review: OcrReview[] = [];

  const note = (name: string, field: OcrField<unknown>): void => {
    checkEvidence(name, field.evidence);
    evidence[name] = field.evidence;

    if (field.evidence.confidence < minConfidence) {
      review.push({
        field: name,
        reason: "low_confidence",
        confidence: field.evidence.confidence,
      });
    }
  };

  for (const name of FIELDS) {
    const field = extraction[name];

    if (field === undefined) {
      if (REQUIRED.has(name)) {
        review.push({ field: name, reason: "missing" });
      }

      continue;
    }

    note(name, field);
  }

  const lines: LineInput[] = [];

  for (const [index, line] of (extraction.lines ?? []).entries()) {
    note(`lines.${index}.description`, line.description);
    note(`lines.${index}.unitAmount`, line.unitAmount);

    if (line.quantity !== undefined) {
      note(`lines.${index}.quantity`, line.quantity);
    }

    lines.push({
      description: line.description.value,
      quantity: line.quantity?.value ?? 1,
      unitAmount: line.unitAmount.value,
    });
  }

  const total = extraction.total?.value;
  const supplier = extraction.supplierName?.value;
  const identifier = extraction.identifier?.value;
  const title = [supplier, identifier].filter(Boolean).join(" ");

  if (lines.length === 0 && total !== undefined) {
    const tax = extraction.taxTotal?.value.amount ?? 0n;

    lines.push({
      description: title === "" ? "Purchase invoice" : title,
      quantity: 1,
      unitAmount: money(total.amount - tax, total.currency),
    });
  }

  const issued = extraction.issuedOn?.value;
  const due = extraction.dueOn?.value;

  const termsDays =
    issued === undefined || due === undefined
      ? undefined
      : issued.until(due).days;

  const currency = total?.currency ?? lines[0]?.unitAmount.currency;
  const vatId = extraction.supplierVatId?.value;

  return {
    input: {
      title: title === "" ? "Purchase invoice" : title,
      direction: "purchase",
      ...(identifier === undefined ? {} : { supplierReference: identifier }),
      ...(currency === undefined ? {} : { currency }),
      ...(termsDays === undefined || termsDays < 0 ? {} : { termsDays }),
    },
    lines,
    evidence,
    review,
    supplier: {
      ...(supplier === undefined ? {} : { name: supplier }),
      ...(vatId === undefined ? {} : { vatId }),
    },
  };
}

/** One stage of a purchase approval. */
export interface PurchaseApprovalStage {
  readonly key: string;
  /** `approval` checks the bill; `payment` releases the payment. */
  readonly kind: "approval" | "payment";
  /** The people who may decide this stage. */
  readonly approvers: readonly string[];
  /** How many different approvers must approve. */
  readonly required: number;
}

/** One person's decision on one stage. */
export interface PurchaseApprovalDecision {
  readonly stage: string;
  readonly userId: string;
  readonly decision: "approve" | "reject";
  readonly at: Temporal.Instant;
}

export type PurchaseApprovalStageStatus =
  | "waiting"
  | "pending"
  | "approved"
  | "rejected";

export interface PurchaseApprovalStageState {
  readonly key: string;
  readonly kind: PurchaseApprovalStage["kind"];
  readonly status: PurchaseApprovalStageStatus;
  readonly approvedBy: readonly string[];
  /** Approvals still missing; 0 once approved. */
  readonly needed: number;
}

export type PurchaseApprovalIssueReason =
  | "requester"
  | "not_an_approver"
  | "stage_not_open"
  | "unknown_stage"
  | "already_approved_earlier_stage";

export interface PurchaseApprovalIssue {
  readonly decision: PurchaseApprovalDecision;
  readonly reason: PurchaseApprovalIssueReason;
}

/** Where a purchase bill stands in its approval and payment stages. */
export interface PurchaseApprovalPlan {
  readonly status: "pending" | "complete" | "rejected";
  readonly stages: readonly PurchaseApprovalStageState[];
  /** The key of the open stage; unset when complete or rejected. */
  readonly current?: string | undefined;
  /** Decisions that were left out, and why. */
  readonly issues: readonly PurchaseApprovalIssue[];
}

/**
 * Works out where a purchase bill stands in its approval, from the stages and
 * the decisions made so far. Stages run in order. A stage needs `required`
 * different approvers from its list. The requester never decides. A person who
 * approved an earlier stage cannot approve a `payment` stage (separation of
 * duties). A rejection ends the process. Decisions that don't count are
 * returned in `issues`.
 */
export function purchaseApproval(input: {
  readonly stages: readonly PurchaseApprovalStage[];
  readonly decisions: readonly PurchaseApprovalDecision[];
  readonly requestedBy: string;
}): PurchaseApprovalPlan {
  const { stages, requestedBy } = input;
  const issues: PurchaseApprovalIssue[] = [];
  const states: PurchaseApprovalStageState[] = [];
  const earlier = new Set<string>();
  const byStage = new Map<string, PurchaseApprovalDecision[]>();

  for (const decision of input.decisions) {
    const list = byStage.get(decision.stage) ?? [];

    list.push(decision);
    byStage.set(decision.stage, list);
  }

  for (const decision of input.decisions) {
    if (!stages.some((stage) => stage.key === decision.stage)) {
      issues.push({ decision, reason: "unknown_stage" });
    }
  }

  let open = true;
  let rejected = false;
  let current: string | undefined;

  for (const stage of stages) {
    if (!open) {
      states.push({
        key: stage.key,
        kind: stage.kind,
        status: "waiting",
        approvedBy: [],
        needed: stage.required,
      });

      for (const decision of byStage.get(stage.key) ?? []) {
        issues.push({ decision, reason: "stage_not_open" });
      }

      continue;
    }

    const approvedBy: string[] = [];
    let rejection = false;

    for (const decision of byStage.get(stage.key) ?? []) {
      if (rejection) {
        continue;
      }

      let reason: PurchaseApprovalIssueReason | undefined;

      if (decision.userId === requestedBy) {
        reason = "requester";
      } else if (!stage.approvers.includes(decision.userId)) {
        reason = "not_an_approver";
      } else if (stage.kind === "payment" && earlier.has(decision.userId)) {
        reason = "already_approved_earlier_stage";
      }

      if (reason !== undefined) {
        issues.push({ decision, reason });
        continue;
      }

      if (decision.decision === "reject") {
        rejection = true;
      } else if (!approvedBy.includes(decision.userId)) {
        approvedBy.push(decision.userId);
      }
    }

    const needed = Math.max(0, stage.required - approvedBy.length);

    if (rejection) {
      states.push({
        key: stage.key,
        kind: stage.kind,
        status: "rejected",
        approvedBy,
        needed,
      });
      rejected = true;
      open = false;
      continue;
    }

    if (needed === 0) {
      for (const user of approvedBy) {
        earlier.add(user);
      }

      states.push({
        key: stage.key,
        kind: stage.kind,
        status: "approved",
        approvedBy,
        needed: 0,
      });
      continue;
    }

    states.push({
      key: stage.key,
      kind: stage.kind,
      status: "pending",
      approvedBy,
      needed,
    });
    current = stage.key;
    open = false;
  }

  return {
    status: rejected
      ? "rejected"
      : current === undefined
        ? "complete"
        : "pending",
    stages: states,
    current: rejected ? undefined : current,
    issues,
  };
}
