import type { BlockCall } from "../../core/block-helpers.ts";
import type { AsyncResult } from "../../core/result.ts";

import { bigintOf } from "../../core/block-helpers.ts";
import {
  enumOrThrow,
  optionalInstant,
  optionalText,
  recordOf,
  requiredInstant,
  textOf,
} from "../shared.ts";
import { many, optional } from "./decode.ts";

/** The kinds of account a posting setup row names. */
export type PostingAccountKind =
  | "sales"
  | "sales_discount"
  | "cogs"
  | "purchase";

const KINDS: readonly PostingAccountKind[] = [
  "sales",
  "sales_discount",
  "cogs",
  "purchase",
];

/**
 * The accounts for a customer group and a product group. A missing group is the
 * default for every group.
 */
export interface PostingSetup {
  readonly organizationId: string;
  readonly customerGroup?: string;
  readonly productGroup?: string;
  readonly salesAccountId?: string;
  readonly salesDiscountAccountId?: string;
  readonly cogsAccountId?: string;
  readonly purchaseAccountId?: string;
  readonly createdAt: Temporal.Instant;
  readonly updatedAt: Temporal.Instant;
}

export interface PostingSetupInput {
  /** Omit it for the default of every customer group. */
  readonly customerGroup?: string;
  /** Omit it for the default of every product group. */
  readonly productGroup?: string;
  readonly salesAccountId?: string;
  readonly salesDiscountAccountId?: string;
  readonly cogsAccountId?: string;
  readonly purchaseAccountId?: string;
}

/** A combination a line asked for that no setup row covered. */
export interface PostingGap {
  readonly customerGroup?: string;
  readonly productGroup?: string;
  readonly kind: PostingAccountKind;
  /** How many lines fell back to the role's account. */
  readonly uses: bigint;
  readonly firstSeenAt: Temporal.Instant;
  readonly lastSeenAt: Temporal.Instant;
}

/**
 * The posting setup matrix: customer group by product group to the revenue,
 * discount, cost of goods and purchase accounts. A document line that carries a
 * `customerGroup` or `productGroup` posts to the most specific row (product
 * group first, then customer group, then the default) and falls back to the
 * role's account with a warning. Posted entries keep the accounts they used.
 */
export interface AccountingPostingSetup {
  /** Saves a row, replacing its accounts. Needs `accounting.manage`. */
  savePostingSetup(input: {
    organizationId: string;
    input: PostingSetupInput;
  }): AsyncResult<PostingSetup>;
  /** Deletes the row of a pair of groups. Needs `accounting.manage`. */
  deletePostingSetup(input: {
    organizationId: string;
    customerGroup?: string;
    productGroup?: string;
  }): AsyncResult<PostingSetup>;
  postingSetup(organizationId: string): AsyncResult<readonly PostingSetup[]>;
  /** The combinations in use that no row covers yet, most used first. */
  postingGaps(organizationId: string): AsyncResult<readonly PostingGap[]>;
  /** The account a line of this kind posts to, or `undefined` for the fallback. */
  resolvePostingAccount(input: {
    organizationId: string;
    kind: PostingAccountKind;
    customerGroup?: string;
    productGroup?: string;
  }): AsyncResult<string | undefined>;
}

function setupOf(value: unknown, fn: string): PostingSetup {
  const row = recordOf(value, fn);

  return {
    organizationId: textOf(row["organizationId"]),
    createdAt: requiredInstant(row["createdAt"], "createdAt"),
    updatedAt: requiredInstant(row["updatedAt"], "updatedAt"),
    ...optional("customerGroup", optionalText(row["customerGroup"])),
    ...optional("productGroup", optionalText(row["productGroup"])),
    ...optional("salesAccountId", optionalText(row["salesAccountId"])),
    ...optional(
      "salesDiscountAccountId",
      optionalText(row["salesDiscountAccountId"]),
    ),
    ...optional("cogsAccountId", optionalText(row["cogsAccountId"])),
    ...optional("purchaseAccountId", optionalText(row["purchaseAccountId"])),
  };
}

function gapOf(value: unknown, fn: string): PostingGap {
  const row = recordOf(value, fn);
  const first = optionalInstant(row["firstSeenAt"]);
  const last = optionalInstant(row["lastSeenAt"]);

  return {
    kind: enumOrThrow(row["kind"], KINDS, "posting account kind"),
    uses: bigintOf(row["uses"], "uses"),
    firstSeenAt: first ?? requiredInstant(row["firstSeenAt"], "firstSeenAt"),
    lastSeenAt: last ?? requiredInstant(row["lastSeenAt"], "lastSeenAt"),
    ...optional("customerGroup", optionalText(row["customerGroup"])),
    ...optional("productGroup", optionalText(row["productGroup"])),
  };
}

export function accountingPostingSetup(
  call: BlockCall,
): AccountingPostingSetup {
  return {
    savePostingSetup: ({ organizationId, input }) =>
      call(
        "upsert_accounting_posting_setup",
        {
          tenant: organizationId,
          customer_group: input.customerGroup ?? null,
          product_group: input.productGroup ?? null,
          sales_account_id: input.salesAccountId ?? null,
          sales_discount_account_id: input.salesDiscountAccountId ?? null,
          cogs_account_id: input.cogsAccountId ?? null,
          purchase_account_id: input.purchaseAccountId ?? null,
        },
        (value) => setupOf(value, "upsert_accounting_posting_setup"),
      ),
    deletePostingSetup: ({ organizationId, customerGroup, productGroup }) =>
      call(
        "delete_accounting_posting_setup",
        {
          tenant: organizationId,
          customer_group: customerGroup ?? null,
          product_group: productGroup ?? null,
        },
        (value) => setupOf(value, "delete_accounting_posting_setup"),
      ),
    postingSetup: (organizationId) =>
      call(
        "list_accounting_posting_setup",
        { tenant: organizationId },
        many("list_accounting_posting_setup", setupOf),
      ),
    postingGaps: (organizationId) =>
      call(
        "list_accounting_posting_gaps",
        { tenant: organizationId },
        many("list_accounting_posting_gaps", gapOf),
      ),
    resolvePostingAccount: ({
      organizationId,
      kind,
      customerGroup,
      productGroup,
    }) =>
      call(
        "accounting_posting_account",
        {
          tenant: organizationId,
          customer_group: customerGroup ?? null,
          product_group: productGroup ?? null,
          kind,
        },
        (value) => optionalText(value),
      ),
  };
}
