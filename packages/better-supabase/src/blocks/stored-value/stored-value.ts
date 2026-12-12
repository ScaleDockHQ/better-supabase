import type { BlockFields, FieldsOf } from "../../core/block-fields.ts";
import type { StandardSchemaV1 } from "../../core/standard.ts";
import type { StoredValue, StoredValueOptions, ValueWallet } from "./types.ts";

import { blockFields } from "../../core/block-fields.ts";
import { withBlockHooks } from "../../core/block-hooks.ts";
import { requireTenant } from "../../core/block-tenant.ts";
import { entityList } from "../../core/entity-list.ts";
import { AsyncResult, ok } from "../../core/result.ts";
import { amountText } from "../money-codec.ts";
import { applyTemporal, blockCall, recordsOf } from "../shared.ts";
import { valueWalletListSurface } from "./lists.ts";
import {
  balanceOf,
  expiredOf,
  issueOf,
  liabilityOf,
  lotOf,
  movementOf,
  movementsOf,
  optional,
  walletOf,
} from "./rows.ts";

interface Ref {
  readonly type: string;
  readonly id: string;
}

interface Target {
  readonly walletId?: string;
  readonly party?: Ref;
  readonly kind?: string;
  readonly unit?: string;
  readonly code?: string;
}

/** What a SQL function reads to find the wallet an input names. */
const targetOf = (input: Target): Readonly<Record<string, unknown>> => ({
  ...optional("walletId", input.walletId),
  ...optional("partyType", input.party?.type),
  ...optional("partyId", input.party?.id),
  ...optional("kind", input.kind),
  ...optional("unit", input.unit),
  ...optional("code", input.code),
});

const referenceOf = (
  ref: Ref | undefined,
): Readonly<Record<string, unknown>> => ({
  ...optional("referenceType", ref?.type),
  ...optional("referenceId", ref?.id),
});

/** The `stored-value` SQL module as typed calls. */
export function createStoredValue<
  S extends StandardSchemaV1 | undefined = undefined,
>(options: StoredValueOptions<S>): StoredValue<FieldsOf<S>> {
  type F = FieldsOf<S>;

  applyTemporal(options);

  const call = blockCall(options.transport, options.schema, options.mappers);

  const tenant = (): AsyncResult<string> => requireTenant(options.tenant);

  const fields: BlockFields<F> = blockFields(options.fields, "wallet fields");

  const wallets = entityList({
    entity: "value_wallet",
    surface: valueWalletListSurface,
    call,
    tenant,
    fn: "list_value_wallets",
    rowOf: walletOf,
  });

  /** A movements result with the wallet's extra fields parsed. */
  const withFields = (
    fn: string,
    value: unknown,
  ): AsyncResult<{
    readonly wallet: ValueWallet<F>;
    readonly movements: readonly ReturnType<typeof movementOf>[];
  }> => {
    const read = movementsOf(value, fn);

    return fields
      .row(read.wallet)
      .map((wallet) => ({ wallet, movements: read.movements }));
  };

  const movements = (
    fn: string,
    args: Readonly<Record<string, unknown>>,
  ): AsyncResult<{
    readonly wallet: ValueWallet<F>;
    readonly movements: readonly ReturnType<typeof movementOf>[];
  }> =>
    call(fn, args, (value) => value).andThen((value) => withFields(fn, value));

  const client: StoredValue<F> = {
    issue: (input) =>
      fields
        .args(input.fields)
        .andThen((checked) =>
          tenant().andThen((organizationId) =>
            call(
              "issue_stored_value",
              {
                tenant: organizationId,
                item: {
                  ...targetOf({
                    ...optional(
                      "walletId",
                      "walletId" in input ? input.walletId : undefined,
                    ),
                    ...optional(
                      "party",
                      "party" in input ? input.party : undefined,
                    ),
                    ...optional(
                      "kind",
                      "kind" in input ? input.kind : undefined,
                    ),
                    ...optional(
                      "unit",
                      "unit" in input ? input.unit : undefined,
                    ),
                  }),
                  quantity: input.quantity.toString(),
                  ...optional("expiresAt", input.expiresAt?.toString()),
                  ...(input.paid === undefined
                    ? {}
                    : {
                        paid: amountText(input.paid),
                        fundingCurrency: input.paid.currency,
                      }),
                  ...optional("source", input.source),
                  ...referenceOf(input.reference),
                  ...optional("requestKey", input.requestKey),
                  ...optional("note", input.note),
                  ...optional("name", input.name),
                  ...optional("metadata", input.metadata),
                },
                ...(checked === undefined ? {} : { fields: checked }),
              },
              (value) => issueOf(value, "issue_stored_value"),
            ).andThen((issued) =>
              fields
                .row(issued.wallet)
                .map((wallet) => ({ ...issued, wallet })),
            ),
          ),
        ),
    consume: (input) =>
      tenant().andThen((organizationId) =>
        movements("consume_stored_value", {
          tenant: organizationId,
          item: {
            ...targetOf({
              ...optional(
                "walletId",
                "walletId" in input ? input.walletId : undefined,
              ),
              ...optional("party", "party" in input ? input.party : undefined),
              ...optional("kind", "kind" in input ? input.kind : undefined),
              ...optional("unit", "unit" in input ? input.unit : undefined),
              ...optional("code", "code" in input ? input.code : undefined),
            }),
            quantity: input.quantity.toString(),
            ...referenceOf(input.reference),
            ...optional("requestKey", input.requestKey),
            ...optional("note", input.note),
          },
        }),
      ),
    refund: (input) =>
      tenant().andThen((organizationId) =>
        movements("refund_stored_value", {
          tenant: organizationId,
          item: {
            walletId: input.walletId,
            ...optional("lotId", input.lotId),
            ...optional("quantity", input.quantity?.toString()),
            ...optional("requestKey", input.requestKey),
            ...optional("note", input.note),
          },
        }),
      ),
    restore: ({ movementId, note }) =>
      movements("restore_stored_value", {
        movement_id: movementId,
        note: note ?? null,
      }),
    expire: ({ asOf } = {}) =>
      tenant().andThen((organizationId) =>
        call(
          "expire_stored_value",
          { tenant: organizationId, as_of: asOf?.toString() ?? null },
          (value) => expiredOf(value, "expire_stored_value"),
        ),
      ),
    close: ({ walletId, note }) =>
      call(
        "close_value_wallet",
        { wallet_id: walletId, note: note ?? null },
        (value) => walletOf(value, "close_value_wallet"),
      ).andThen(fields.row),
    get: (walletId) =>
      call("get_value_wallet", { wallet_id: walletId }, (value) =>
        walletOf(value, "get_value_wallet"),
      ).andThen(fields.row),
    findGiftCard: (code) =>
      tenant().andThen((organizationId) =>
        call("find_gift_card", { tenant: organizationId, code }, (value) =>
          value === null ? null : walletOf(value, "find_gift_card"),
        ).andThen((found): AsyncResult<ValueWallet<F> | null> =>
          found === null
            ? AsyncResult.from(() => Promise.resolve(ok(null)))
            : fields.row(found),
        ),
      ),
    list: (list = {}) =>
      tenant().andThen((organizationId) =>
        call(
          "list_value_wallets",
          {
            tenant: organizationId,
            filters: {
              ...optional("kind", list.kind),
              ...optional("unit", list.unit),
              ...optional("status", list.status),
              ...(list.party === undefined
                ? {}
                : { partyType: list.party.type, partyId: list.party.id }),
              ...optional("search", list.search),
              ...optional("limit", list.pageSize),
            },
          },
          (value) =>
            recordsOf(value, "list_value_wallets").map((row) =>
              walletOf(row, "list_value_wallets"),
            ),
        ).andThen(fields.rows),
      ),
    walletPage: (page = {}) =>
      wallets
        .page(page)
        .andThen((read) =>
          fields.rows(read.items).map((items) => ({ ...read, items })),
        ),
    walletFacets: wallets.facets,
    walletCount: wallets.count,
    lots: (walletId) =>
      call("list_value_lots", { wallet_id: walletId }, (value) =>
        recordsOf(value, "list_value_lots").map((row) =>
          lotOf(row, "list_value_lots"),
        ),
      ),
    movements: ({ walletId, limit }) =>
      call(
        "list_value_movements",
        { wallet_id: walletId, max_rows: limit ?? null },
        (value) =>
          recordsOf(value, "list_value_movements").map((row) =>
            movementOf(row, "list_value_movements"),
          ),
      ),
    balances: (party) =>
      tenant().andThen((organizationId) =>
        call(
          "value_balances",
          {
            tenant: organizationId,
            party_type: party.type,
            party_id: party.id,
          },
          (value) =>
            recordsOf(value, "value_balances").map((row) =>
              balanceOf(row, "value_balances"),
            ),
        ),
      ),
    liability: () =>
      tenant().andThen((organizationId) =>
        call("stored_value_liability", { tenant: organizationId }, (value) =>
          liabilityOf(value, "stored_value_liability"),
        ),
      ),
  };

  return withBlockHooks(client, options.hooks, {
    block: "stored-value",
    ...(options.logger ? { logger: options.logger } : {}),
  });
}
