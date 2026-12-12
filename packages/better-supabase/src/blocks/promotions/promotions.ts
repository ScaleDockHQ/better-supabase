import type { Money } from "../../commerce/money.ts";
import type {
  BlockFields,
  FieldsOf,
  RowFields,
} from "../../core/block-fields.ts";
import type { BlockHooks } from "../../core/block-hooks.ts";
import type { Logger } from "../../core/logger.ts";
import type { StandardSchemaV1 } from "../../core/standard.ts";
import type { BlockOptions } from "../shared.ts";

import {
  blockFields,
  getFields,
  rowFields,
  writeFields,
} from "../../core/block-fields.ts";
import { withBlockHooks } from "../../core/block-hooks.ts";
import { dbError } from "../../core/errors.ts";
import { AsyncResult, err, ok } from "../../core/result.ts";
import { PROMOTION_KINDS } from "../orders/codecs.ts";
import {
  applyTemporal,
  bigintOf,
  blockCall,
  instantArg,
  isRecord,
  nullableText,
  recordOf,
  recordsOf,
  textOf,
} from "../shared.ts";

export { PROMOTION_KINDS };

export type PromotionKind = (typeof PROMOTION_KINDS)[number];

export const PROMOTION_SCOPES = [
  "order",
  "products",
  "categories",
  "collections",
] as const;

export type PromotionScope = (typeof PROMOTION_SCOPES)[number];

/** What a promotion takes off. */
export type PromotionDiscount =
  | {
      readonly kind: "percentage";
      /**
       * Basis points off: a whole number above 0 and at most 10000 (100
       * percent), such as `1250` for 12.5 percent.
       */
      readonly discountBps: number;
    }
  | { readonly kind: "fixed"; readonly amount: Money }
  | { readonly kind: "free_shipping" };

export interface PromotionsOptions<
  S extends StandardSchemaV1 | undefined = undefined,
> extends BlockOptions {
  /**
   * A Standard Schema for the extra columns of the promotions table (columns
   * the app's schema files add to the table): writes are validated, reads
   * parsed.
   */
  readonly fields?: S;
  /** `withBlockHooks` hooks around any promotions method. */
  readonly hooks?: NoInfer<BlockHooks<Promotions<FieldsOf<S>>>>;
  /** Receives the errors `after` hooks throw. Default: `console`. */
  readonly logger?: Logger;
}

export interface PromotionInput<F extends object = Record<never, never>> {
  /** Updates this promotion; creates one when left out. */
  readonly id?: string;
  readonly name: string;
  readonly description?: string;
  readonly discount: PromotionDiscount;
  /** The cart subtotal before discounts that the promotion needs. */
  readonly minSubtotal?: Money;
  /** Default `order`, the whole cart. */
  readonly scope?: PromotionScope;
  /**
   * Product, category or collection ids for the other scopes. A category
   * includes its children.
   */
  readonly targets?: readonly string[];
  readonly startsAt?: Temporal.Instant;
  readonly endsAt?: Temporal.Instant;
  /** Redemptions across every customer. */
  readonly usageLimit?: number;
  /** Redemptions per customer, counted by user id and by email. */
  readonly perCustomerLimit?: number;
  /** Combines with other stackable promotions. Default `false`. */
  readonly stackable?: boolean;
  /** Higher applies first. Default `0`. */
  readonly priority?: number;
  /** Applies to every cart it fits without a code. Default `false`. */
  readonly automatic?: boolean;
  /** Default `true`. */
  readonly active?: boolean;
  /**
   * Values for the app's extra columns (the columns the app's schema files
   * add); left out keeps the stored ones.
   */
  readonly fields?: Partial<F> & Readonly<Record<string, unknown>>;
}

/** A saved promotion: its id and the app's extra columns. */
export interface SavedPromotion<F extends object = Record<never, never>> {
  readonly id: string;
  /**
   * The app's extra columns (the columns the app's schema files add), by column
   * name.
   */
  readonly fields: RowFields<F>;
}

interface CodeLimit {
  /** Redemptions of each code. */
  readonly usageLimit?: number;
}

/** Explicit codes, or `count` generated ones. */
export type CodesInput =
  | (CodeLimit & { readonly codes: readonly string[] })
  | (CodeLimit & {
      readonly count: number;
      /** Put before 8 random characters, such as `BF-`. */
      readonly prefix?: string;
    });

export interface PromotionCode {
  readonly id: string;
  readonly code: string;
}

export interface AppliedCode {
  readonly codeId: string;
  readonly code: string;
  readonly promotionId: string;
}

/**
 * The line-items documents `blocks.promotions.options.documents` attaches
 * discounts to.
 */
export const DISCOUNT_DOCUMENT_TYPES = ["quote", "invoice"] as const;

export type DiscountDocumentType = (typeof DISCOUNT_DOCUMENT_TYPES)[number];

/** A quote or an invoice, by type and id. */
export interface DiscountDocument {
  readonly type: DiscountDocumentType;
  readonly id: string;
}

/** A discount on a whole document, as `setDocumentDiscounts` takes it. */
export type DocumentDiscountInput =
  | {
      readonly kind: "percentage";
      /** Basis points off: above 0 and at most 10000. */
      readonly discountBps: number;
      readonly label?: string;
    }
  | {
      readonly kind: "fixed";
      /** In the document's currency. */
      readonly amount: Money;
      readonly label?: string;
    };

/** A document discount, by hand or from a promotion code. */
export interface DocumentDiscount {
  readonly id: string;
  readonly kind: "percentage" | "fixed";
  readonly discountBps: number | null;
  readonly amount: Money | null;
  readonly label: string | null;
  /** The promotion that gave it, or `null` for one set by hand. */
  readonly promotionId: string | null;
  readonly codeId: string | null;
  /** The order it applies in, from 1. */
  readonly sequence: number;
}

/** A promotion code applied to a document. */
export interface AppliedDocumentCode {
  readonly discountId: string;
  readonly promotionId: string;
  readonly codeId: string | null;
  readonly code: string;
  /** `false` when the document already held the promotion. */
  readonly applied: boolean;
  /** What the discount took off, in the document's currency's minor units. */
  readonly amount: bigint;
}

export interface Promotions<F extends object = Record<never, never>> {
  /**
   * Refused with `PROMOTIONS_INVALID` when the discount, limits or targets
   * don't fit.
   */
  savePromotion(input: {
    organizationId: string;
    input: PromotionInput<F>;
  }): AsyncResult<SavedPromotion<F>>;
  /**
   * A promotion with one code: `savePromotion` then `createCodes` with `code`.
   * When the code is refused (`PROMOTIONS_CODE_TAKEN`) and the promotion was
   * new (no `input.id`), it deletes the promotion again, so a retry starts
   * clean.
   */
  createWithCode(input: {
    organizationId: string;
    input: PromotionInput<F>;
    code: string;
    usageLimit?: number | undefined;
  }): AsyncResult<{
    readonly promotion: SavedPromotion<F>;
    readonly code: PromotionCode;
  }>;
  setPromotionActive(input: {
    promotionId: string;
    active: boolean;
  }): AsyncResult<boolean>;
  /**
   * Refused with `PROMOTIONS_IN_USE` once an order redeemed it; deactivate it
   * instead.
   */
  deletePromotion(promotionId: string): AsyncResult<boolean>;
  /**
   * Codes are stored upper case. Refused with `PROMOTIONS_CODE_TAKEN` for a
   * code the organization has.
   */
  createCodes(input: {
    promotionId: string;
    input: CodesInput;
  }): AsyncResult<readonly PromotionCode[]>;
  deleteCode(codeId: string): AsyncResult<boolean>;
  /** Adds a code to the shopper's cart; `priceCart` then shows the discount. */
  applyCode(input: { cartId: string; code: string }): AsyncResult<AppliedCode>;
  /** Resolves to `false` when the cart didn't hold the code. */
  removeCode(input: { cartId: string; code: string }): AsyncResult<boolean>;
  /**
   * The document's discounts in the order they apply. Needs
   * `blocks.promotions.options.documents` to name the document type.
   */
  listDocumentDiscounts(
    document: DiscountDocument,
  ): AsyncResult<readonly DocumentDiscount[]>;
  /**
   * Replaces the discounts set by hand; a promotion's discounts stay and apply
   * after them. Refused with `PROMOTIONS_DOCUMENT_LOCKED` once the document's
   * lines are locked (a sent quote, an issued invoice).
   */
  setDocumentDiscounts(input: {
    document: DiscountDocument;
    discounts: readonly DocumentDiscountInput[];
  }): AsyncResult<readonly DocumentDiscount[]>;
  /**
   * Applies a promotion code to a document and redeems it there; applying it
   * again changes nothing. Refused with `PROMOTIONS_CODE_INVALID`,
   * `PROMOTIONS_LIMIT_REACHED` or `PROMOTIONS_NOT_APPLICABLE`.
   */
  applyDocumentCode(input: {
    document: DiscountDocument;
    code: string;
  }): AsyncResult<AppliedDocumentCode>;
  /**
   * Takes the code's discount off the document and releases its redemption.
   * Resolves to `false` when the document didn't hold the code.
   */
  removeDocumentCode(input: {
    document: DiscountDocument;
    code: string;
  }): AsyncResult<boolean>;
}

const isTrue = (value: unknown): boolean => value === true;

function promotionData(
  input: PromotionInput,
): Record<string, unknown> | string {
  const { discount, minSubtotal } = input;

  const currency =
    discount.kind === "fixed"
      ? discount.amount.currency
      : minSubtotal?.currency;

  if (
    discount.kind === "percentage" &&
    (!Number.isInteger(discount.discountBps) ||
      discount.discountBps <= 0 ||
      discount.discountBps > 10_000)
  ) {
    return "discountBps is a whole number above 0 and at most 10000";
  }

  if (
    discount.kind === "fixed" &&
    minSubtotal !== undefined &&
    minSubtotal.currency !== discount.amount.currency
  ) {
    return `the minimum subtotal is in ${minSubtotal.currency}, the discount in ${discount.amount.currency}`;
  }

  return {
    name: input.name,
    description: input.description ?? null,
    kind: discount.kind,
    discountBps: discount.kind === "percentage" ? discount.discountBps : null,
    amount:
      discount.kind === "fixed" ? discount.amount.amount.toString() : null,
    currency: currency ?? null,
    minSubtotal: minSubtotal?.amount.toString() ?? null,
    scope: input.scope ?? "order",
    targets: input.targets ?? [],
    startsAt: instantArg(input.startsAt) ?? null,
    endsAt: instantArg(input.endsAt) ?? null,
    usageLimit: input.usageLimit ?? null,
    perCustomerLimit: input.perCustomerLimit ?? null,
    stackable: input.stackable ?? false,
    priority: input.priority ?? 0,
    automatic: input.automatic ?? false,
    active: input.active ?? true,
  };
}

function codesOf(value: unknown): readonly PromotionCode[] {
  if (!Array.isArray(value)) {
    return [];
  }

  return value
    .filter(isRecord)
    .map((entry) => ({ id: textOf(entry["id"]), code: textOf(entry["code"]) }));
}

function documentDiscountsOf(value: unknown): readonly DocumentDiscount[] {
  return recordsOf(value, "document discounts").map((row) => {
    const currency = nullableText(row["currency"]);
    const amount = row["amount"];

    return {
      id: textOf(row["id"]),
      kind: row["kind"] === "fixed" ? "fixed" : "percentage",
      discountBps:
        typeof row["discountBps"] === "number" ? row["discountBps"] : null,
      amount:
        currency === null || amount === null || amount === undefined
          ? null
          : { amount: bigintOf(amount, "amount"), currency },
      label: nullableText(row["label"]),
      promotionId: nullableText(row["promotionId"]),
      codeId: nullableText(row["codeId"]),
      sequence: Number(row["sequence"]),
    };
  });
}

function discountArg(discount: DocumentDiscountInput): Record<string, unknown> {
  return discount.kind === "percentage"
    ? {
        kind: "percentage",
        discountBps: discount.discountBps,
        label: discount.label ?? null,
      }
    : {
        kind: "fixed",
        amount: discount.amount.amount.toString(),
        currency: discount.amount.currency,
        label: discount.label ?? null,
      };
}

/**
 * Coupons, codes, usage limits and stacking rules over the `promotions` SQL
 * module; `orders` prices them into carts.
 */
export function createPromotions<
  S extends StandardSchemaV1 | undefined = undefined,
>(options: PromotionsOptions<S>): Promotions<FieldsOf<S>> {
  type F = FieldsOf<S>;

  applyTemporal(options);
  const call = blockCall(options.transport, options.schema, options.mappers);

  const fields: BlockFields<F> = blockFields(
    options.fields,
    "promotion fields",
  );

  const promotions: Promotions<F> = {
    createWithCode: ({ organizationId, input, code, usageLimit }) =>
      hooked.savePromotion({ organizationId, input }).andThen((promotion) =>
        AsyncResult.from(async () => {
          const created = await hooked.createCodes({
            promotionId: promotion.id,
            input: {
              codes: [code],
              ...(usageLimit === undefined ? {} : { usageLimit }),
            },
          });

          if (!created.ok) {
            if (input.id === undefined) {
              await hooked.deletePromotion(promotion.id);
            }

            return created;
          }

          const [saved] = created.data;

          return saved
            ? ok({ promotion, code: saved })
            : err(dbError("unexpected", "the code wasn't created"));
        }),
      ),
    savePromotion: ({ organizationId, input }) => {
      const data = promotionData(input);

      if (typeof data === "string") {
        return AsyncResult.err(
          dbError("invalid_request", data, { hint: "PROMOTIONS_INVALID" }),
        );
      }

      return writeFields(fields, input.fields, (checked) =>
        call(
          "upsert_promotion",
          {
            tenant: organizationId,
            promotion: input.id ?? null,
            data,
            fields: checked,
          },
          (value) => {
            const row = recordOf(value, "upsert_promotion");

            return { id: textOf(row["id"]), fields: rowFields(row["fields"]) };
          },
        ),
      ).andThen((saved) => getFields(fields, saved));
    },
    setPromotionActive: ({ promotionId, active }) =>
      call("set_promotion_active", { promotion: promotionId, active }, isTrue),
    deletePromotion: (promotionId) =>
      call("delete_promotion", { promotion: promotionId }, isTrue),
    createCodes: ({ promotionId, input }) =>
      call(
        "create_promotion_codes",
        {
          promotion: promotionId,
          codes: "codes" in input ? input.codes : null,
          count: "count" in input ? input.count : null,
          prefix: "count" in input ? (input.prefix ?? null) : null,
          usage_limit: input.usageLimit ?? null,
        },
        codesOf,
      ),
    deleteCode: (codeId) =>
      call("delete_promotion_code", { code: codeId }, isTrue),
    applyCode: ({ cartId, code }) =>
      call("apply_promotion_code", { cart: cartId, code }, (value) => {
        const row = recordOf(value, "apply_promotion_code");

        return {
          codeId: textOf(row["codeId"]),
          code: textOf(row["code"]),
          promotionId: textOf(row["promotionId"]),
        };
      }),
    removeCode: ({ cartId, code }) =>
      call("remove_promotion_code", { cart: cartId, code }, isTrue),
    listDocumentDiscounts: (document) =>
      call(
        "list_document_discounts",
        { subject_type: document.type, subject_id: document.id },
        documentDiscountsOf,
      ),
    setDocumentDiscounts: ({ document, discounts }) =>
      call(
        "set_document_discounts",
        {
          subject_type: document.type,
          subject_id: document.id,
          discounts: discounts.map(discountArg),
        },
        documentDiscountsOf,
      ),
    applyDocumentCode: ({ document, code }) =>
      call(
        "apply_document_promotion",
        { subject_type: document.type, subject_id: document.id, code },
        (value) => {
          const row = recordOf(value, "apply_document_promotion");

          return {
            discountId: textOf(row["discountId"]),
            promotionId: textOf(row["promotionId"]),
            codeId: nullableText(row["codeId"]),
            code: textOf(row["code"]),
            applied: row["applied"] === true,
            amount: bigintOf(row["amount"] ?? "0", "amount"),
          };
        },
      ),
    removeDocumentCode: ({ document, code }) =>
      call(
        "remove_document_promotion",
        { subject_type: document.type, subject_id: document.id, code },
        isTrue,
      ),
  };

  // Helpers call the hooked client, so app hooks see each step.
  const hooked: Promotions<F> = withBlockHooks(promotions, options.hooks, {
    block: "promotions",
    ...(options.logger ? { logger: options.logger } : {}),
  });

  return hooked;
}
