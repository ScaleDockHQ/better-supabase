import type {
  Count,
  FacetResult,
  ListPage,
  PageOptions,
} from "../../core/block-helpers.ts";
import type { BlockHooks } from "../../core/block-hooks.ts";
import type { CountOptions, FacetOptions } from "../../core/entity-list.ts";
import type { AsyncResult } from "../../core/result.ts";
import type {
  WarrantyDecision,
  WarrantyFeedbackStatus,
  WarrantyLineKind,
  WarrantyStatus,
} from "../../sql/modules/warranty-values.ts";
import type { BlockOptions } from "../shared.ts";

import { withBlockHooks } from "../../core/block-hooks.ts";
import { requireTenant } from "../../core/block-tenant.ts";
import { entityList } from "../../core/entity-list.ts";
import {
  WARRANTY_DECISIONS,
  WARRANTY_FEEDBACK_STATUSES,
  WARRANTY_LINE_KINDS,
  WARRANTY_STATUSES,
} from "../../sql/modules/warranty-values.ts";
import {
  applyTemporal,
  bigintOf,
  blockCall,
  enumOrThrow,
  optionalInstant,
  optionalText,
  recordOf,
  recordsOf,
  requiredInstant,
  textOf,
} from "../shared.ts";
import { warrantyClaimListSurface } from "./lists.ts";

/** One part, labour or other cost a claim asks the supplier for. */
export interface WarrantyClaimLineInput {
  readonly kind: WarrantyLineKind;
  readonly description: string;
  /** Default 1. Decimal text, such as `"1.5"` hours. */
  readonly quantity?: string;
  /** The line total, in the claim currency's minor units. */
  readonly amount: bigint;
  /** The serial of the part replaced, such as a battery's. */
  readonly serial?: string;
  /**
   * A `labour` line's manufacturer labour-time code, such as the code of the
   * repair in the manufacturer's labour-time guide.
   */
  readonly labourCode?: string;
  /** A `labour` line's allowed minutes under `labourCode`. */
  readonly labourMinutes?: number;
}

/** A claim line as stored. */
export interface WarrantyClaimLine {
  readonly id: string;
  readonly kind: WarrantyLineKind;
  readonly description: string;
  readonly quantity: string;
  readonly amount: bigint;
  readonly serial?: string;
  readonly labourCode?: string;
  readonly labourMinutes?: number;
}

/** What the manufacturer reported back on a claim. */
export interface WarrantyClaimFeedback {
  readonly id: string;
  readonly status: WarrantyFeedbackStatus;
  readonly message?: string;
  readonly reference?: string;
  readonly recordedBy?: string;
  readonly createdAt: Temporal.Instant;
}

/** An amount credited back onto the record a claim came from. */
export interface WarrantyClaimCredit {
  readonly id: string;
  readonly claimId: string;
  readonly source: { readonly type: string; readonly id: string };
  readonly amount: bigint;
  readonly currency: string;
  readonly note?: string;
  readonly createdAt: Temporal.Instant;
}

/** What `createClaim` takes. `amount` is minor units. */
export interface WarrantyClaimInput {
  readonly title: string;
  /**
   * The asset the claim covers. Leave it out for a part or purchase without
   * one.
   */
  readonly assetId?: string;
  /**
   * Covered amount, in the currency's minor units. With `lines` it may be left
   * out and becomes their total.
   */
  readonly amount?: bigint;
  /** Part and labour lines; the claim amount becomes their total. */
  readonly lines?: readonly WarrantyClaimLineInput[];
  /** The supplier's return or RMA number. */
  readonly reference?: string;
  /** The record the claim came from, such as the work order. */
  readonly source?: { readonly type: string; readonly id: string };
  /** An ISO 4217 code, such as `EUR`. */
  readonly currency: string;
  /** The supplier. A claim names this, `manufacturer`, or both. */
  readonly supplierId?: string;
  /** The manufacturer. A claim names this, `supplierId`, or both. */
  readonly manufacturer?: string;
}

/** A filter for `list`. */
export interface WarrantyClaimListOptions {
  readonly status?: WarrantyStatus;
  readonly assetId?: string;
  /** Claims that came from this record, such as one work order. */
  readonly sourceId?: string;
  readonly limit?: number;
}

/** A warranty claim. */
export interface WarrantyClaim {
  readonly id: string;
  readonly organizationId: string;
  readonly title: string;
  /** The asset the claim covers, or `null` for a claim without one. */
  readonly assetId: string | null;
  readonly amount: bigint;
  readonly currency: string;
  readonly status: WarrantyStatus;
  readonly supplierId?: string;
  readonly manufacturer?: string;
  readonly decision?: string;
  readonly decidedAt?: Temporal.Instant;
  readonly decidedBy?: string;
  readonly reference?: string;
  readonly source?: { readonly type: string; readonly id: string };
  /** What the supplier agreed to pay: the amount, less, or 0 when denied. */
  readonly approvedAmount?: bigint;
  /** What the supplier paid or credited so far. */
  readonly receivedAmount: bigint;
  /** What was credited back onto the source record so far. */
  readonly creditedAmount: bigint;
  /** The manufacturer's feedback, oldest first. */
  readonly feedback: readonly WarrantyClaimFeedback[];
  readonly lines: readonly WarrantyClaimLine[];
}

/** Warranty claims for an organization's assets. */
export interface Warranty {
  /** Files a draft claim. Needs `warranty.write`. */
  createClaim(input: WarrantyClaimInput): AsyncResult<WarrantyClaim>;
  /** Moves a draft claim to `submitted`. Needs `warranty.write`. */
  submit(id: string): AsyncResult<WarrantyClaim>;
  /**
   * Moves `submitted` to `approved` or `denied`, or either of those to
   * `closed`. Approving or denying stores `decision`. Needs `warranty.decide`.
   */
  decide(
    id: string,
    status: WarrantyDecision,
    decision?: string,
    options?: {
      /** With `approved`: what the supplier pays, at most the amount. */
      readonly approvedAmount?: bigint;
    },
  ): AsyncResult<WarrantyClaim>;
  /**
   * Replaces a draft claim's lines; the amount becomes their total. Needs
   * `warranty.write`.
   */
  setLines(input: {
    claimId: string;
    lines: readonly WarrantyClaimLineInput[];
  }): AsyncResult<WarrantyClaim>;
  /**
   * Books money the supplier paid or credited on an approved claim. The total
   * stays within the approved amount. Needs `warranty.decide`.
   */
  recordReceipt(input: {
    claimId: string;
    amount: bigint;
  }): AsyncResult<WarrantyClaim>;
  /**
   * Files what the manufacturer reported back on a submitted claim. A
   * `reference`, such as the manufacturer's claim number, replaces the claim's.
   * Needs `warranty.decide`.
   */
  recordFeedback(input: {
    claimId: string;
    status: WarrantyFeedbackStatus;
    message?: string;
    reference?: string;
  }): AsyncResult<WarrantyClaim>;
  /**
   * Books an amount back onto the record the claim came from, such as its work
   * order. The claim needs a `source`, and the credits stay within what the
   * manufacturer paid. Needs `warranty.decide`.
   */
  credit(input: {
    claimId: string;
    amount: bigint;
    note?: string;
  }): AsyncResult<WarrantyClaim>;
  /**
   * The credits booked back onto one record, such as a work order, oldest
   * first. Needs `warranty.read`.
   */
  creditsOf(source: {
    readonly type: string;
    readonly id: string;
  }): AsyncResult<readonly WarrantyClaimCredit[]>;
  /**
   * Claims of the caller's organization, newest first. Needs `warranty.read`.
   *
   * A capped convenience; `page` pages by keyset (ADR 1077).
   */
  list(
    options?: WarrantyClaimListOptions,
  ): AsyncResult<readonly WarrantyClaim[]>;
  /** One claim by id. Needs `warranty.read`. */
  get(id: string): AsyncResult<WarrantyClaim>;
  /**
   * One keyset page of claims, in the order of `sort` (newest first by
   * default): the rows, `hasMore` and a `nextCursor` to pass as `after`. Needs
   * `warranty.read`.
   */
  page(options?: PageOptions): AsyncResult<ListPage<WarrantyClaim>>;
  /** The claims per status, under the page's filters. */
  facets(options?: FacetOptions): AsyncResult<readonly FacetResult[]>;
  /** How many claims match the page's filters. */
  count(options?: CountOptions): AsyncResult<Count>;
}

/** What `createWarranty` takes: a transport and the caller's organization. */
export interface WarrantyOptions extends BlockOptions {
  readonly hooks?: BlockHooks<Warranty>;
}

function claimOf(value: unknown, fn: string): WarrantyClaim {
  const row = recordOf(value, fn);
  const supplierId = optionalText(row["supplierId"]);
  const manufacturer = optionalText(row["manufacturer"]);
  const decision = optionalText(row["decision"]);
  const decidedAt = optionalInstant(row["decidedAt"]);
  const decidedBy = optionalText(row["decidedBy"]);
  const reference = optionalText(row["reference"]);
  const sourceType = optionalText(row["sourceType"]);
  const sourceId = optionalText(row["sourceId"]);
  const approved = optionalText(row["approvedAmount"]);

  return {
    id: textOf(row["id"]),
    organizationId: textOf(row["organizationId"]),
    title: textOf(row["title"]),
    assetId: optionalText(row["assetId"]) ?? null,
    amount: bigintOf(row["amount"], "amount"),
    currency: textOf(row["currency"]),
    status: enumOrThrow(row["status"], WARRANTY_STATUSES, "status"),
    ...(supplierId === undefined ? {} : { supplierId }),
    ...(manufacturer === undefined ? {} : { manufacturer }),
    ...(decision === undefined ? {} : { decision }),
    ...(decidedAt === undefined ? {} : { decidedAt }),
    ...(decidedBy === undefined ? {} : { decidedBy }),
    ...(reference === undefined ? {} : { reference }),
    ...(sourceType === undefined || sourceId === undefined
      ? {}
      : { source: { type: sourceType, id: sourceId } }),
    ...(approved === undefined
      ? {}
      : { approvedAmount: bigintOf(approved, "approvedAmount") }),
    receivedAmount: bigintOf(row["receivedAmount"] ?? "0", "receivedAmount"),
    creditedAmount: bigintOf(row["creditedAmount"] ?? "0", "creditedAmount"),
    feedback: recordsOf(row["feedback"] ?? [], fn).map((item) =>
      feedbackOf(item, fn),
    ),
    lines: recordsOf(row["lines"] ?? [], fn).map((line) => lineOf(line, fn)),
  };
}

function feedbackOf(value: unknown, fn: string): WarrantyClaimFeedback {
  const row = recordOf(value, fn);
  const message = optionalText(row["message"]);
  const reference = optionalText(row["reference"]);
  const recordedBy = optionalText(row["recordedBy"]);

  return {
    id: textOf(row["id"]),
    status: enumOrThrow(
      row["status"],
      WARRANTY_FEEDBACK_STATUSES,
      "feedback status",
    ),
    createdAt: requiredInstant(row["createdAt"], "createdAt"),
    ...(message === undefined ? {} : { message }),
    ...(reference === undefined ? {} : { reference }),
    ...(recordedBy === undefined ? {} : { recordedBy }),
  };
}

function creditOf(value: unknown, fn: string): WarrantyClaimCredit {
  const row = recordOf(value, fn);
  const note = optionalText(row["note"]);

  return {
    id: textOf(row["id"]),
    claimId: textOf(row["claimId"]),
    source: { type: textOf(row["sourceType"]), id: textOf(row["sourceId"]) },
    amount: bigintOf(row["amount"], "amount"),
    currency: textOf(row["currency"]),
    createdAt: requiredInstant(row["createdAt"], "createdAt"),
    ...(note === undefined ? {} : { note }),
  };
}

function lineOf(value: unknown, fn: string): WarrantyClaimLine {
  const row = recordOf(value, fn);
  const serial = optionalText(row["serial"]);
  const labourCode = optionalText(row["labourCode"]);
  const labourMinutes = row["labourMinutes"];

  return {
    id: textOf(row["id"]),
    kind: enumOrThrow(row["kind"], WARRANTY_LINE_KINDS, "line kind"),
    description: textOf(row["description"]),
    quantity: textOf(row["quantity"]),
    amount: bigintOf(row["amount"], "amount"),
    ...(serial === undefined ? {} : { serial }),
    ...(labourCode === undefined ? {} : { labourCode }),
    ...(typeof labourMinutes === "number" ? { labourMinutes } : {}),
  };
}

const linesArg = (lines: readonly WarrantyClaimLineInput[]) =>
  lines.map((line) => ({
    kind: line.kind,
    description: line.description,
    quantity: line.quantity ?? "1",
    amount: line.amount.toString(),
    ...(line.serial === undefined ? {} : { serial: line.serial }),
    ...(line.labourCode === undefined ? {} : { labourCode: line.labourCode }),
    ...(line.labourMinutes === undefined
      ? {}
      : { labourMinutes: line.labourMinutes }),
  }));

/**
 * Warranty claims: a supplier or manufacturer, an asset, a covered amount, a
 * status and a decision. Attachments use the claim subject.
 */
export function createWarranty(options: WarrantyOptions): Warranty {
  applyTemporal(options);
  const call = blockCall(options.transport, options.schema, options.mappers);
  const tenant = (): AsyncResult<string> => requireTenant(options.tenant);
  const claim = (fn: string) => (value: unknown) => claimOf(value, fn);

  const claims = entityList({
    entity: "warranty_claim",
    surface: warrantyClaimListSurface,
    call,
    tenant,
    fn: "list_warranty_claims",
    rowOf: claimOf,
  });

  const client: Warranty = {
    createClaim: (input) =>
      tenant().andThen((organizationId) =>
        call(
          "create_warranty_claim",
          {
            tenant: organizationId,
            input: {
              title: input.title,
              ...(input.assetId === undefined
                ? {}
                : { assetId: input.assetId }),
              ...(input.amount === undefined
                ? {}
                : { amount: input.amount.toString() }),
              currency: input.currency,
              ...(input.lines === undefined
                ? {}
                : { lines: linesArg(input.lines) }),
              ...(input.reference === undefined
                ? {}
                : { reference: input.reference }),
              ...(input.source === undefined
                ? {}
                : { source: { type: input.source.type, id: input.source.id } }),
              ...(input.supplierId === undefined
                ? {}
                : { supplierId: input.supplierId }),
              ...(input.manufacturer === undefined
                ? {}
                : { manufacturer: input.manufacturer }),
            },
          },
          claim("create_warranty_claim"),
        ),
      ),
    submit: (id) =>
      call(
        "submit_warranty_claim",
        { claim_id: id },
        claim("submit_warranty_claim"),
      ),
    decide: (id, status, decision, options = {}) =>
      call(
        "decide_warranty_claim",
        {
          claim_id: id,
          next_status: enumOrThrow(status, WARRANTY_DECISIONS, "status"),
          decision: decision ?? null,
          approved_amount: options.approvedAmount?.toString() ?? null,
        },
        claim("decide_warranty_claim"),
      ),
    setLines: ({ claimId, lines }) =>
      call(
        "set_warranty_claim_lines",
        { claim_id: claimId, lines: linesArg(lines) },
        claim("set_warranty_claim_lines"),
      ),
    recordReceipt: ({ claimId, amount }) =>
      call(
        "record_warranty_claim_receipt",
        { claim_id: claimId, amount: amount.toString() },
        claim("record_warranty_claim_receipt"),
      ),
    recordFeedback: ({ claimId, status, message, reference }) =>
      call(
        "record_warranty_feedback",
        {
          claim_id: claimId,
          status: enumOrThrow(status, WARRANTY_FEEDBACK_STATUSES, "status"),
          message: message ?? null,
          reference: reference ?? null,
        },
        claim("record_warranty_feedback"),
      ),
    credit: ({ claimId, amount, note }) =>
      call(
        "credit_warranty_claim",
        { claim_id: claimId, amount: amount.toString(), note: note ?? null },
        claim("credit_warranty_claim"),
      ),
    creditsOf: (source) =>
      tenant().andThen((organizationId) =>
        call(
          "list_warranty_credits",
          {
            tenant: organizationId,
            source_type: source.type,
            source_id: source.id,
          },
          (value) =>
            recordsOf(value, "list_warranty_credits").map((row) =>
              creditOf(row, "list_warranty_credits"),
            ),
        ),
      ),
    list: (list = {}) =>
      tenant().andThen((organizationId) =>
        call(
          "list_warranty_claims",
          {
            tenant: organizationId,
            filters: {
              ...(list.status === undefined ? {} : { status: list.status }),
              ...(list.assetId === undefined ? {} : { assetId: list.assetId }),
              ...(list.sourceId === undefined
                ? {}
                : { sourceId: list.sourceId }),
              ...(list.limit === undefined ? {} : { limit: list.limit }),
            },
          },
          (value) =>
            recordsOf(value, "list_warranty_claims").map((row) =>
              claimOf(row, "list_warranty_claims"),
            ),
        ),
      ),
    get: (id) =>
      call("get_warranty_claim", { claim_id: id }, claim("get_warranty_claim")),
    page: claims.page,
    facets: claims.facets,
    count: claims.count,
  };

  return withBlockHooks(client, options.hooks);
}
