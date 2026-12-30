import type { ResolvedConfig } from "../config/index.ts";
import type { OperationHooks } from "../core/block-operations.ts";
import type { DbError } from "../core/errors.ts";
import type { Result } from "../core/result.ts";
import type { OperationContext, OperationDefinition } from "./types.ts";

import { startOperation } from "../core/block-operations.ts";
import { dbError } from "../core/errors.ts";
import { err, ok } from "../core/result.ts";
import { defineOperation } from "./operation.ts";

/** Minimal RPC client surface accepted by block operations. */
export interface BlockOperationClient {
  rpc(
    fn: string,
    args?: Readonly<Record<string, unknown>>,
  ): PromiseLike<{ readonly data: unknown; readonly error: unknown }>;
}

/** Options for building a block's operation definitions. */
export interface BlockOperationsOptions {
  /**
   * Override permission keys by operation name (for example from
   * `listActions(config)`).
   */
  readonly permissions?: Readonly<Record<string, string>>;
  /** Optional lifecycle hooks with compensation (`defineOperationHooks`). */
  readonly operationHooks?: OperationHooks<Readonly<Record<string, unknown>>>;
}

type BlockOpDescriptor = {
  readonly name: string;
  readonly block: string;
  readonly title: string;
  readonly description: string;
  readonly fn: string;
  readonly permission: string;
  readonly subjectType: string;
  readonly risk: "low" | "medium" | "high";
  readonly idempotent: boolean;
  /**
   * Whether the function has an `idempotency_key` argument. Without one the key
   * works through `ctx.claims` only: PostgREST finds no function for a call
   * with an argument it doesn't have.
   */
  readonly keyArgument?: true;
  /** The events the function records, some of them only in some cases. */
  readonly emits: readonly string[];
  /** Hint codes the function raises. */
  readonly errors: readonly string[];
};

async function invokeBlockRpc(
  descriptor: BlockOpDescriptor,
  input: Readonly<Record<string, unknown>>,
  ctx: OperationContext<BlockOperationClient>,
  hooks: OperationHooks<Readonly<Record<string, unknown>>> | undefined,
): Promise<Result<unknown>> {
  const client = ctx.db;

  if (client === undefined || typeof client.rpc !== "function") {
    return err(
      dbError(
        "unexpected",
        `Operation "${descriptor.name}" requires ctx.db with rpc()`,
      ),
    );
  }

  const op =
    hooks === undefined
      ? undefined
      : startOperation(hooks, {
          block: descriptor.block,
          operation: descriptor.name,
        });

  const args: Record<string, unknown> = {
    ...input,
    ...(descriptor.keyArgument === true && ctx.idempotencyKey !== undefined
      ? { idempotency_key: ctx.idempotencyKey }
      : {}),
  };

  const response = await client.rpc(descriptor.fn, args);

  if (response.error !== null && response.error !== undefined) {
    let error: DbError;

    if (
      typeof response.error === "object" &&
      "kind" in response.error &&
      "message" in response.error
    ) {
      // SAFETY: checked DbError shape above.
      error = response.error as DbError;
    } else {
      let msg = `RPC ${descriptor.fn} failed`;

      if (typeof response.error === "object" && "message" in response.error) {
        // SAFETY: checked object with message property above.
        msg = String((response.error as { readonly message: unknown }).message);
      }

      error = dbError("unexpected", msg);
    }

    if (op !== undefined) {
      await op.fail(error);
    }

    return err(error);
  }

  return ok(response.data);
}

function buildBlockOperations(
  descriptors: readonly BlockOpDescriptor[],
  options: BlockOperationsOptions = {},
): readonly OperationDefinition<
  Readonly<Record<string, unknown>>,
  unknown,
  BlockOperationClient
>[] {
  return descriptors.map((descriptor) =>
    defineOperation<
      Readonly<Record<string, unknown>>,
      unknown,
      BlockOperationClient
    >({
      name: descriptor.name,
      title: descriptor.title,
      description: descriptor.description,
      permission:
        options.permissions?.[descriptor.name] ?? descriptor.permission,
      meta: { risk: descriptor.risk, effects: ["write"] },
      subject: { type: descriptor.subjectType },
      idempotent: descriptor.idempotent,
      emits: descriptor.emits,
      errors: descriptor.errors,
      handler: (input, ctx) =>
        invokeBlockRpc(descriptor, input, ctx, options.operationHooks),
    }),
  );
}

const INVENTORY_DESCRIPTORS: readonly BlockOpDescriptor[] = [
  {
    name: "inventory.adjust",
    block: "inventory",
    title: "Adjust stock",
    description: "Adjusts on-hand stock for a variant at a location.",
    fn: "adjust_stock",
    permission: "inventory.manage",
    subjectType: "stock_level",
    risk: "medium",
    idempotent: true,
    keyArgument: true,
    emits: ["stock.adjusted"],
    errors: [
      "INVENTORY_LOCATION_NOT_FOUND",
      "INVENTORY_FORBIDDEN",
      "INVENTORY_VARIANT_NOT_FOUND",
      "INVENTORY_QUANTITY_INVALID",
      "INVENTORY_REASON_INVALID",
      "STOCK_REQUEST_REUSED",
      "STOCK_PERIOD_CLOSED",
    ],
  },
  {
    name: "inventory.receive",
    block: "inventory",
    title: "Receive purchase order",
    description: "Receives stock lines on a purchase order.",
    fn: "receive_purchase_order",
    permission: "inventory.purchase",
    subjectType: "purchase_order",
    risk: "medium",
    idempotent: true,
    emits: ["purchase_order.received", "inventory_receipt.created"],
    errors: [
      "INVENTORY_PURCHASE_ORDER_NOT_FOUND",
      "INVENTORY_FORBIDDEN",
      "INVENTORY_PURCHASE_ORDER_STATUS",
      "INVENTORY_LINES_INVALID",
      "INVENTORY_LOCATION_NOT_FOUND",
      "INVENTORY_LINE_NOT_FOUND",
      "INVENTORY_OVER_RECEIPT",
    ],
  },
  {
    name: "inventory.transfer_ship",
    block: "inventory",
    title: "Ship stock transfer",
    description: "Ships a stock transfer out of its source location.",
    fn: "ship_transfer",
    permission: "inventory.manage",
    subjectType: "transfer",
    risk: "medium",
    idempotent: true,
    emits: ["transfer.shipped"],
    errors: [
      "INVENTORY_TRANSFER_NOT_FOUND",
      "INVENTORY_FORBIDDEN",
      "INVENTORY_TRANSFER_STATUS",
    ],
  },
  {
    name: "inventory.transfer_receive",
    block: "inventory",
    title: "Receive stock transfer",
    description: "Receives a stock transfer into its destination location.",
    fn: "receive_transfer",
    permission: "inventory.manage",
    subjectType: "transfer",
    risk: "medium",
    idempotent: true,
    emits: ["transfer.received"],
    errors: [
      "INVENTORY_TRANSFER_NOT_FOUND",
      "INVENTORY_FORBIDDEN",
      "INVENTORY_TRANSFER_STATUS",
    ],
  },
  {
    name: "inventory.count_post",
    block: "inventory",
    title: "Post stock count",
    description: "Posts a stock count and books variance movements.",
    fn: "post_stock_count",
    permission: "inventory.manage",
    subjectType: "stock_count",
    risk: "high",
    idempotent: true,
    emits: [],
    errors: [
      "ACTOR_APPROVAL_FORBIDDEN",
      "INVENTORY_COUNT_NOT_FOUND",
      "INVENTORY_FORBIDDEN",
      "INVENTORY_COUNT_CLOSED",
    ],
  },
];

const ASSETS_DESCRIPTORS: readonly BlockOpDescriptor[] = [
  {
    name: "assets.transfer",
    block: "assets",
    title: "Transfer asset ownership",
    description:
      "Transfers ownership of an asset to a new owner or ownership kind.",
    fn: "transfer_asset",
    permission: "assets.assign",
    subjectType: "asset",
    risk: "high",
    idempotent: true,
    emits: ["asset.transferred"],
    errors: [
      "ASSETS_NOT_FOUND",
      "ASSETS_FORBIDDEN",
      "ASSETS_RETIRED",
      "ASSETS_OWNERSHIP_INVALID",
      "ASSETS_ASSIGNEE_INVALID",
      "ASSETS_TRANSFER_DATE_INVALID",
    ],
  },
  {
    name: "assets.assign",
    block: "assets",
    title: "Assign asset",
    description: "Assigns an asset to a holder or location.",
    fn: "assign_asset",
    permission: "assets.assign",
    subjectType: "asset",
    risk: "medium",
    idempotent: true,
    emits: ["asset.assigned"],
    errors: [
      "ASSETS_NOT_FOUND",
      "ASSETS_FORBIDDEN",
      "ASSETS_RETIRED",
      "ASSETS_ASSIGNEE_INVALID",
    ],
  },
  {
    name: "assets.hold",
    block: "assets",
    title: "Place asset hold",
    description:
      "Places a calendar hold on an asset for a time range. Needs the `holds` option of the assets block.",
    fn: "hold_asset",
    permission: "assets.assign",
    subjectType: "asset",
    risk: "medium",
    idempotent: true,
    emits: ["asset.hold_placed"],
    errors: ["ASSETS_NOT_FOUND", "ASSETS_FORBIDDEN", "ASSET_HELD"],
  },
  {
    name: "assets.release_hold",
    block: "assets",
    title: "Release asset hold",
    description:
      "Releases an active hold on an asset. Needs the `holds` option of the assets block.",
    fn: "release_asset_hold",
    permission: "assets.assign",
    subjectType: "asset",
    risk: "low",
    idempotent: true,
    emits: ["asset.hold_released"],
    errors: ["ASSETS_FORBIDDEN"],
  },
];

const RENTALS_DESCRIPTORS: readonly BlockOpDescriptor[] = [
  {
    name: "rentals.check_out",
    block: "rentals",
    title: "Check out rental",
    description: "Checks out a reserved rental asset to the customer.",
    fn: "check_out_rental",
    permission: "rentals.manage",
    subjectType: "rental",
    risk: "medium",
    idempotent: true,
    emits: ["rental.started"],
    errors: [
      "RENTAL_NOT_FOUND",
      "RENTAL_STATUS_INVALID",
      "RENTAL_HANDOVER_INVALID",
    ],
  },
  {
    name: "rentals.check_in",
    block: "rentals",
    title: "Check in rental",
    description: "Checks in a returned rental asset.",
    fn: "check_in_rental",
    permission: "rentals.manage",
    subjectType: "rental",
    risk: "medium",
    idempotent: true,
    emits: ["rental.returned", "rental.line_added"],
    errors: [
      "RENTAL_NOT_FOUND",
      "RENTAL_STATUS_INVALID",
      "RENTAL_HANDOVER_INVALID",
    ],
  },
  {
    name: "rentals.close",
    block: "rentals",
    title: "Close rental",
    description: "Closes a returned rental and posts final charges.",
    fn: "close_rental",
    permission: "rentals.manage",
    subjectType: "rental",
    risk: "high",
    idempotent: true,
    emits: ["rental.closed"],
    errors: [
      "ACTOR_APPROVAL_FORBIDDEN",
      "RENTAL_NOT_FOUND",
      "RENTAL_STATUS_INVALID",
      "RENTAL_LINE_INVALID",
    ],
  },
  {
    name: "rentals.cancel",
    block: "rentals",
    title: "Cancel rental",
    description: "Cancels a rental, with an optional fee.",
    fn: "cancel_rental",
    permission: "rentals.manage",
    subjectType: "rental",
    risk: "medium",
    idempotent: true,
    emits: ["rental.cancelled", "rental.line_added"],
    errors: [
      "RENTAL_NOT_FOUND",
      "RENTAL_STATUS_INVALID",
      "RENTAL_TERMS_INVALID",
    ],
  },
];

const LEASES_DESCRIPTORS: readonly BlockOpDescriptor[] = [
  {
    name: "leases.activate",
    block: "leases",
    title: "Activate lease",
    description: "Activates a draft lease and holds its deposit.",
    fn: "activate_lease",
    permission: "leases.manage",
    subjectType: "lease",
    risk: "high",
    idempotent: true,
    emits: ["lease.activated"],
    errors: [
      "ACTOR_APPROVAL_FORBIDDEN",
      "LEASE_NOT_FOUND",
      "LEASE_STATUS_INVALID",
      "LEASE_OVERLAP",
    ],
  },
  {
    name: "leases.renew",
    block: "leases",
    title: "Renew lease",
    description: "Renews an active lease for a new term.",
    fn: "renew_lease",
    permission: "leases.manage",
    subjectType: "lease",
    risk: "high",
    idempotent: true,
    emits: ["lease.renewed"],
    errors: [
      "LEASE_NOT_FOUND",
      "LEASE_STATUS_INVALID",
      "LEASE_TERMS_INVALID",
      "LEASE_OVERLAP",
    ],
  },
  {
    name: "leases.terminate",
    block: "leases",
    title: "Terminate lease",
    description: "Terminates an active lease and settles its deposit.",
    fn: "terminate_lease",
    permission: "leases.manage",
    subjectType: "lease",
    risk: "high",
    idempotent: true,
    emits: ["lease.terminated"],
    errors: [
      "ACTOR_APPROVAL_FORBIDDEN",
      "LEASE_NOT_FOUND",
      "LEASE_STATUS_INVALID",
      "LEASE_TERMS_INVALID",
      "LEASE_DEPOSIT_INVALID",
    ],
  },
  {
    name: "leases.post_rent",
    block: "leases",
    title: "Post due lease rent",
    description: "Posts due rent charges or invoices for active leases.",
    fn: "post_due_rent",
    permission: "leases.manage",
    subjectType: "lease",
    risk: "high",
    idempotent: true,
    emits: ["lease.charged"],
    errors: ["ACTOR_APPROVAL_FORBIDDEN", "LEASES_FORBIDDEN"],
  },
];

const BOOKINGS_DESCRIPTORS: readonly BlockOpDescriptor[] = [
  {
    name: "bookings.reserve",
    block: "bookings",
    title: "Reserve booking",
    description: "Reserves a booking slot for a service and resource.",
    fn: "hold_booking",
    permission: "bookings.create",
    subjectType: "booking",
    risk: "medium",
    idempotent: true,
    emits: ["booking.reserved", "booking.confirmed", "booking.charge_added"],
    errors: [
      "BOOKING_SERVICE_NOT_FOUND",
      "BOOKING_FORBIDDEN",
      "BOOKING_RESOURCE_NOT_FOUND",
      "BOOKING_PARTY_INVALID",
      "BOOKING_SLOT_UNAVAILABLE",
    ],
  },
  {
    name: "bookings.confirm",
    block: "bookings",
    title: "Confirm booking",
    description: "Confirms a reserved booking.",
    fn: "confirm_booking",
    permission: "bookings.manage",
    subjectType: "booking",
    risk: "low",
    idempotent: true,
    emits: ["booking.confirmed"],
    errors: [
      "BOOKING_NOT_FOUND",
      "BOOKING_FORBIDDEN",
      "BOOKING_HOLD_EXPIRED",
      "BOOKING_DEPOSIT_DUE",
      "BOOKING_APPROVAL_REQUIRED",
      "BOOKING_OFFER_UNCLAIMED",
    ],
  },
  {
    name: "bookings.cancel",
    block: "bookings",
    title: "Cancel booking",
    description: "Cancels a booking and releases its resource hold.",
    fn: "cancel_booking",
    permission: "bookings.manage",
    subjectType: "booking",
    risk: "medium",
    idempotent: true,
    emits: [
      "booking.cancelled",
      "booking.charge_added",
      "booking_waitlist_entry.withdrawn",
    ],
    errors: [
      "BOOKING_NOT_FOUND",
      "BOOKING_FORBIDDEN",
      "BOOKING_CANCEL_TOO_LATE",
    ],
  },
];

const CONTRACTS_DESCRIPTORS: readonly BlockOpDescriptor[] = [
  {
    name: "contracts.decide_coverage",
    block: "contracts",
    title: "Decide coverage",
    description:
      "Evaluates coverages and stores the payer decision for a work line.",
    fn: "decide_coverage",
    permission: "contracts.manage",
    subjectType: "contract",
    risk: "medium",
    idempotent: true,
    emits: [],
    errors: [
      "ACTOR_APPROVAL_FORBIDDEN",
      "CONTRACT_FORBIDDEN",
      "COVERAGE_NOT_FOUND",
    ],
  },
  {
    name: "contracts.redecide_coverage",
    block: "contracts",
    title: "Re-decide coverage",
    description:
      "Re-evaluates coverage for a work line after a rejected claim.",
    fn: "redecide_coverage",
    permission: "contracts.manage",
    subjectType: "contract",
    risk: "medium",
    idempotent: true,
    emits: [],
    errors: [
      "ACTOR_APPROVAL_FORBIDDEN",
      "CONTRACT_NOT_FOUND",
      "CONTRACT_FORBIDDEN",
    ],
  },
  {
    name: "contracts.grant_warranty",
    block: "contracts",
    title: "Grant warranty coverage",
    description: "Creates warranty coverage for an asset.",
    fn: "grant_warranty",
    permission: "contracts.manage",
    subjectType: "asset",
    risk: "medium",
    idempotent: true,
    emits: ["contract_coverage.activated"],
    errors: ["CONTRACT_FORBIDDEN", "COVERAGE_INVALID"],
  },
];

const SUBSCRIPTIONS_DESCRIPTORS: readonly BlockOpDescriptor[] = [
  {
    name: "subscriptions.activate",
    block: "subscriptions",
    title: "Activate subscription",
    description: "Activates a subscription.",
    fn: "activate_subscription",
    permission: "subscriptions.manage",
    subjectType: "subscription",
    risk: "medium",
    idempotent: true,
    emits: ["subscription.activated"],
    errors: ["SUBSCRIPTION_NOT_FOUND", "SUBSCRIPTION_STATUS_INVALID"],
  },
  {
    name: "subscriptions.change_quantity",
    block: "subscriptions",
    title: "Change subscription quantity",
    description:
      "Changes seat quantity on a subscription with optional proration.",
    fn: "change_subscription_quantity",
    permission: "subscriptions.manage",
    subjectType: "subscription",
    risk: "medium",
    idempotent: true,
    emits: [],
    errors: ["SUBSCRIPTION_NOT_FOUND", "SUBSCRIPTION_FORBIDDEN"],
  },
  {
    name: "subscriptions.pause",
    block: "subscriptions",
    title: "Pause subscription",
    description: "Pauses an active subscription.",
    fn: "pause_subscription",
    permission: "subscriptions.manage",
    subjectType: "subscription",
    risk: "medium",
    idempotent: true,
    emits: ["subscription.paused"],
    errors: ["SUBSCRIPTION_NOT_FOUND", "SUBSCRIPTION_STATUS_INVALID"],
  },
  {
    name: "subscriptions.resume",
    block: "subscriptions",
    title: "Resume subscription",
    description: "Resumes a paused subscription.",
    fn: "resume_subscription",
    permission: "subscriptions.manage",
    subjectType: "subscription",
    risk: "medium",
    idempotent: true,
    emits: ["subscription.resumed"],
    errors: ["SUBSCRIPTION_NOT_FOUND", "SUBSCRIPTION_STATUS_INVALID"],
  },
  {
    name: "subscriptions.close",
    block: "subscriptions",
    title: "Close subscription",
    description: "Closes a subscription.",
    fn: "close_subscription",
    permission: "subscriptions.manage",
    subjectType: "subscription",
    risk: "high",
    idempotent: true,
    emits: ["subscription.closed"],
    errors: [
      "SUBSCRIPTION_NOT_FOUND",
      "SUBSCRIPTION_STATUS_INVALID",
      "SUBSCRIPTION_UNBILLED",
    ],
  },
];

const INVOICES_DESCRIPTORS: readonly BlockOpDescriptor[] = [
  {
    name: "invoices.issue",
    block: "invoices",
    title: "Issue invoice",
    description:
      "Gives a draft invoice or credit note its number and makes it final.",
    fn: "issue_invoice",
    permission: "invoices.write",
    subjectType: "invoice",
    risk: "high",
    idempotent: true,
    emits: ["invoice.issued", "invoice.credited", "invoice.paid"],
    errors: [
      "INVOICE_NOT_FOUND",
      "INVOICE_FORBIDDEN",
      "INVOICE_NOT_DRAFT",
      "INVOICE_EMPTY",
      "INVOICE_DUE_INVALID",
      "INVOICE_CREDIT_TOO_LARGE",
    ],
  },
  {
    name: "invoices.record_payment",
    block: "invoices",
    title: "Record invoice payment",
    description:
      "Records a payment on an issued invoice, or a refund when the amount is negative. A reference that was recorded before adds nothing.",
    fn: "record_invoice_payment",
    permission: "invoices.write",
    subjectType: "invoice",
    risk: "high",
    idempotent: true,
    emits: ["invoice.payment_recorded", "invoice.paid"],
    errors: [
      "INVOICE_NOT_FOUND",
      "INVOICE_FORBIDDEN",
      "INVOICE_NOT_PAYABLE",
      "INVOICE_PAYMENT_INVALID",
      "INVOICE_CURRENCY_MISMATCH",
      "INVOICE_REFUND_TOO_LARGE",
    ],
  },
  {
    name: "invoices.reverse_payment",
    block: "invoices",
    title: "Reverse invoice payment",
    description:
      "Reverses a payment that was recorded by mistake. A payment provider's payment is refunded through the provider instead.",
    fn: "reverse_invoice_payment",
    permission: "invoices.manage",
    subjectType: "invoice",
    risk: "high",
    idempotent: true,
    emits: ["invoice.payment_reversed"],
    errors: [
      "INVOICE_PAYMENT_NOT_FOUND",
      "INVOICE_PAYMENT_PROVIDER",
      "INVOICE_PAYMENT_REVERSED",
      "INVOICE_CREDIT_INSUFFICIENT",
    ],
  },
  {
    name: "invoices.credit",
    block: "invoices",
    title: "Credit invoice",
    description:
      "Drafts a credit note for an issued invoice, for every line or for the lines given. Issue the draft to apply it.",
    fn: "credit_invoice",
    permission: "invoices.write",
    subjectType: "invoice",
    risk: "medium",
    idempotent: true,
    emits: ["invoice.created"],
    errors: [
      "INVOICE_NOT_FOUND",
      "INVOICE_FORBIDDEN",
      "INVOICE_NOT_CREDITABLE",
    ],
  },
  {
    name: "invoices.void",
    block: "invoices",
    title: "Void invoice",
    description:
      "Voids an invoice without payments or credits. Only a person may do this, not an agent acting for them.",
    fn: "void_invoice",
    permission: "invoices.manage",
    subjectType: "invoice",
    risk: "high",
    idempotent: true,
    emits: ["invoice.voided"],
    errors: [
      "ACTOR_APPROVAL_FORBIDDEN",
      "INVOICE_NOT_FOUND",
      "INVOICE_FORBIDDEN",
      "INVOICE_NOT_VOIDABLE",
    ],
  },
  {
    name: "invoices.write_off",
    block: "invoices",
    title: "Write off invoice",
    description:
      "Marks an open invoice as uncollectible. Only a person may do this, not an agent acting for them.",
    fn: "write_off_invoice",
    permission: "invoices.manage",
    subjectType: "invoice",
    risk: "high",
    idempotent: true,
    emits: ["invoice.uncollected"],
    errors: [
      "ACTOR_APPROVAL_FORBIDDEN",
      "INVOICE_NOT_FOUND",
      "INVOICE_FORBIDDEN",
      "INVOICE_NOT_OPEN",
    ],
  },
];

const BY_BLOCK: Readonly<Record<string, readonly BlockOpDescriptor[]>> = {
  inventory: INVENTORY_DESCRIPTORS,
  assets: ASSETS_DESCRIPTORS,
  rentals: RENTALS_DESCRIPTORS,
  leases: LEASES_DESCRIPTORS,
  bookings: BOOKINGS_DESCRIPTORS,
  contracts: CONTRACTS_DESCRIPTORS,
  subscriptions: SUBSCRIPTIONS_DESCRIPTORS,
  invoices: INVOICES_DESCRIPTORS,
};

/** Operations exported by the inventory block. */
export function inventoryOperations(
  options?: BlockOperationsOptions,
): readonly OperationDefinition<
  Readonly<Record<string, unknown>>,
  unknown,
  BlockOperationClient
>[] {
  return buildBlockOperations(INVENTORY_DESCRIPTORS, options);
}

/** Operations exported by the assets block. */
export function assetsOperations(
  options?: BlockOperationsOptions,
): readonly OperationDefinition<
  Readonly<Record<string, unknown>>,
  unknown,
  BlockOperationClient
>[] {
  return buildBlockOperations(ASSETS_DESCRIPTORS, options);
}

/** Operations exported by the rentals block. */
export function rentalsOperations(
  options?: BlockOperationsOptions,
): readonly OperationDefinition<
  Readonly<Record<string, unknown>>,
  unknown,
  BlockOperationClient
>[] {
  return buildBlockOperations(RENTALS_DESCRIPTORS, options);
}

/** Operations exported by the leases block. */
export function leasesOperations(
  options?: BlockOperationsOptions,
): readonly OperationDefinition<
  Readonly<Record<string, unknown>>,
  unknown,
  BlockOperationClient
>[] {
  return buildBlockOperations(LEASES_DESCRIPTORS, options);
}

/** Operations exported by the bookings block. */
export function bookingsOperations(
  options?: BlockOperationsOptions,
): readonly OperationDefinition<
  Readonly<Record<string, unknown>>,
  unknown,
  BlockOperationClient
>[] {
  return buildBlockOperations(BOOKINGS_DESCRIPTORS, options);
}

/** Operations exported by the contracts block. */
export function contractsOperations(
  options?: BlockOperationsOptions,
): readonly OperationDefinition<
  Readonly<Record<string, unknown>>,
  unknown,
  BlockOperationClient
>[] {
  return buildBlockOperations(CONTRACTS_DESCRIPTORS, options);
}

/** Operations exported by the subscriptions block. */
export function subscriptionsOperations(
  options?: BlockOperationsOptions,
): readonly OperationDefinition<
  Readonly<Record<string, unknown>>,
  unknown,
  BlockOperationClient
>[] {
  return buildBlockOperations(SUBSCRIPTIONS_DESCRIPTORS, options);
}

/** Operations exported by the invoices block. */
export function invoicesOperations(
  options?: BlockOperationsOptions,
): readonly OperationDefinition<
  Readonly<Record<string, unknown>>,
  unknown,
  BlockOperationClient
>[] {
  return buildBlockOperations(INVOICES_DESCRIPTORS, options);
}

/**
 * Returns the block operation definitions for every installed block in
 * `config`. A resolved config names them in `blockNames`: its `blocks` is empty
 * when the config lists blocks by name only. The keys of `blocks` count only
 * for an object without `blockNames`.
 */
export function blockOperations(
  config: Pick<ResolvedConfig, "blocks"> &
    Partial<Pick<ResolvedConfig, "blockNames">>,
  options: BlockOperationsOptions = {},
): readonly OperationDefinition<
  Readonly<Record<string, unknown>>,
  unknown,
  BlockOperationClient
>[] {
  const installed = config.blockNames ?? Object.keys(config.blocks);
  const descriptors: BlockOpDescriptor[] = [];

  for (const name of installed) {
    const list = BY_BLOCK[name];

    if (list !== undefined) {
      descriptors.push(...list);
    }
  }

  return buildBlockOperations(descriptors, options);
}
