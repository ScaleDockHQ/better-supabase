import type {
  BlockSqlContext,
  BlockSqlContractFunction,
  ExtraColumn,
} from "../context.ts";

import { sqlIdent, sqlString } from "../../core/template.ts";
import { tryColumnType } from "../column-type.ts";
import { extraFieldsArg, fail } from "../shared.ts";
import { columns } from "./inventory-stock.ts";

/** A line's unit cost: minor units as digits (ADR 0037). */
export const UNIT_COST = "'^[0-9]{1,18}$'";

/** A uuid in a line's JSON, as a quoted pattern. */
export const UUID =
  "'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$'";

const QUANTITY = "'^[0-9]{1,14}([.][0-9]{1,6})?$'";

/** What `linesCheck` lets through besides a list of unique keys. */
interface LinesCheckOptions {
  /** The key may be on several lines. */
  readonly repeat?: boolean;
  /** The list may have no lines. */
  readonly empty?: boolean;
}

/**
 * Raises unless `lines` is a non-empty array of objects whose `key` is a uuid
 * (once each, unless `repeat`) and whose `quantity` is a positive number with
 * up to six decimals. The variant's scale decides how many it may have (ADR
 * 0127). `empty` also accepts a list without lines.
 */
export function linesCheck(
  lines: string,
  key: string,
  extra = "",
  { repeat = false, empty = false }: LinesCheckOptions = {},
): string {
  const unique = repeat
    ? ""
    : `
    or (select count(distinct e ->> '${key}') from jsonb_array_elements(${lines}) e) <> jsonb_array_length(${lines})`;

  return `if jsonb_typeof(${lines}) is distinct from 'array'${empty ? "" : ` or jsonb_array_length(${lines}) = 0`}
    or exists (
      select 1 from jsonb_array_elements(${lines}) e
      where jsonb_typeof(e) <> 'object'
        or coalesce(e ->> '${key}', '') !~ ${UUID}
        or case when coalesce(e ->> 'quantity', '') ~ ${QUANTITY} then (e ->> 'quantity')::numeric <= 0 else true end${extra}
    )${unique} then
    ${fail("INVENTORY_LINES_INVALID", `lines must be a ${empty ? "" : "non-empty "}list with ${repeat ? `a ${key}` : `a unique ${key}`} and a positive quantity each`, "22023")}
  end if;`;
}

/** The purchase order columns the block's purchase order functions write. */
const WRITTEN_COLUMNS = [
  "location",
  "supplierType",
  "supplierId",
  "expectedAt",
  "note",
  "placedAt",
] as const;

/** Whether the app maps column `column` of `table` to `null` in the config. */
const mappedAway = (
  ctx: BlockSqlContext,
  table: string,
  column: string,
): boolean => ctx.config.columns[table]?.[column] === null;

/**
 * How the block renders its purchase order functions: `checked`, callable by
 * users who hold the purchase keys, or `unchecked`, under `_unchecked` names
 * for the service role and the app's own functions (`options
 * .purchaseOrderFunctions: "unchecked"`). Undefined with the option `false` or
 * without the order tables. Throws when the app maps a column they write to
 * `null`.
 */
export function purchaseOrderMode(
  ctx: BlockSqlContext,
): "checked" | "unchecked" | undefined {
  if (!ctx.hasTable("purchaseOrders") || !ctx.hasTable("purchaseOrderLines")) {
    return undefined;
  }

  const unchecked = ctx.option("purchaseOrderFunctions") === "unchecked";

  if (!unchecked && !ctx.flag("purchaseOrderFunctions", true)) {
    return undefined;
  }

  const away = WRITTEN_COLUMNS.filter(
    (column) =>
      mappedAway(ctx, "purchaseOrders", column) &&
      !(column === "supplierType" && purchaseSupplier(ctx) !== undefined),
  );

  if (away.length > 0) {
    throw new TypeError(
      `blocks.inventory.columns.purchaseOrders maps ${away.join(", ")} to null, which the purchase order functions write; set blocks.inventory.options.purchaseOrderFunctions to false to keep only the reads${away.includes("supplierType") ? ", or name the one supplier type in blocks.inventory.options.purchaseSupplier" : ""}`,
    );
  }

  return unchecked ? "unchecked" : "checked";
}

/**
 * Whether a user can call the block's purchase order functions, so another
 * function may call them and leave the permission check to them. False in
 * `unchecked` mode, where a purchase order starts in the app's own function.
 */
export const purchaseOrderWrites = (ctx: BlockSqlContext): boolean =>
  purchaseOrderMode(ctx) === "checked";

/**
 * Whether purchase orders have `column`, one the functions write. With the
 * functions on it is required, as before the option: the block adds it to an
 * adopted table that lacks it. Without them it is there only when the table has
 * it.
 */
export function orderHas(ctx: BlockSqlContext, column: string): boolean {
  return purchaseOrderMode(ctx) === undefined
    ? ctx.has("purchaseOrders", column)
    : !mappedAway(ctx, "purchaseOrders", column);
}

/**
 * `options.purchaseSupplier`: the one record type every purchase order's
 * supplier has, so the table needs no type column.
 */
export function purchaseSupplier(ctx: BlockSqlContext): string | undefined {
  const type = ctx.option("purchaseSupplier");

  if (type === undefined) {
    return undefined;
  }

  if (typeof type !== "string" || type.trim() === "") {
    throw new TypeError(
      "blocks.inventory.options.purchaseSupplier must be a record type",
    );
  }

  return type;
}

/** The SQL of an order's supplier, read and written as text. */
export interface PurchaseSupplierSql {
  /** The supplier's type on order row `alias`, as text. */
  readonly type: (alias: string) => string;
  /** The supplier's id on order row `alias`, as text. */
  readonly id: (alias: string) => string;
  /** The text `value` as the id column's type; null when it isn't one. */
  readonly cast: (value: string) => string;
}

/**
 * How the purchase orders table holds the supplier. An app's table may keep the
 * id in a column of another type, such as a `uuid` foreign key, so the block
 * reads it as text and casts what it writes.
 */
export function purchaseSupplierSql(ctx: BlockSqlContext): PurchaseSupplierSql {
  const po = columns(ctx, "purchaseOrders");
  const fixed = purchaseSupplier(ctx);
  const own = ctx.owns("purchaseOrders");

  return {
    type: (alias) =>
      fixed === undefined
        ? `${alias}.${po("supplierType")}`
        : `case when ${alias}.${po("supplierId")} is not null then ${sqlString(fixed)} end`,
    id: (alias) => `${alias}.${po("supplierId")}${own ? "" : "::text"}`,
    cast: (value) =>
      own
        ? value
        : tryColumnType(
            ctx.table("purchaseOrders"),
            ctx.colName("purchaseOrders", "supplierId"),
            value,
          ),
  };
}

/**
 * `options.optionalPurchaseLocation`: an order may have no location. Its
 * quantities don't count as incoming, and each receipt names where the goods
 * went.
 */
export const optionalPurchaseLocation = (ctx: BlockSqlContext): boolean =>
  ctx.flag("optionalPurchaseLocation", false);

/**
 * The times a purchase order was received, closed and cancelled, written once
 * the app maps the column in `columns.purchaseOrders`.
 */
export const PURCHASE_ORDER_TIMES = [
  "receivedAt",
  "closedAt",
  "cancelledAt",
] as const;

/** Whether the app maps the purchase order time `logical`. */
export const hasOrderTime = (
  ctx: BlockSqlContext,
  logical: (typeof PURCHASE_ORDER_TIMES)[number],
): boolean =>
  typeof ctx.config.columns["purchaseOrders"]?.[logical] === "string" &&
  ctx.has("purchaseOrders", logical);

/** The columns the app's files add to the purchase orders or their lines. */
export function purchaseExtras(
  ctx: BlockSqlContext,
  table: "purchaseOrders" | "purchaseOrderLines",
): readonly ExtraColumn[] {
  const times = new Set(
    table === "purchaseOrders"
      ? PURCHASE_ORDER_TIMES.filter((time) => hasOrderTime(ctx, time)).map(
          (time) => ctx.colName("purchaseOrders", time),
        )
      : [],
  );

  return ctx.extraColumns(table).filter((extra) => !times.has(extra.name));
}

/** `options.repeatPurchaseVariants`: a variant may be on several lines. */
export const repeatVariants = (ctx: BlockSqlContext): boolean =>
  ctx.flag("repeatPurchaseVariants", false);

/** Raises unless every line's `variantId` is a variant of the tenant. */
export function linesVariantCheck(
  ctx: BlockSqlContext,
  lines: string,
  tenant: string,
): string {
  const catalog = ctx.of("catalog");
  const v = columns(catalog, "variants");

  return `if exists (
    select 1 from jsonb_array_elements(${lines}) e
    where not exists (select 1 from ${catalog.table("variants")} cv where cv.${v("id")} = (e ->> 'variantId')::uuid and cv.${v("tenant")} = ${tenant})
  ) then
    ${fail("INVENTORY_VARIANT_NOT_FOUND", "a line names a variant outside this organization", "P0002")}
  end if;`;
}

/**
 * `options.closedStatus`: a placed purchase order can be closed short with
 * `close_purchase_order`, and the block's own status column takes `closed`.
 */
export const closedStatus = (ctx: BlockSqlContext): boolean =>
  ctx.flag("closedStatus", false);

/**
 * `options.overReceipt: "confirm"`: a line receives more than it still owes
 * only when the receipt says so with `allowOverReceipt`.
 */
export const confirmsOverReceipt = (ctx: BlockSqlContext): boolean =>
  ctx.option("overReceipt") === "confirm";

/**
 * `options.overReceipt`: `undefined` when a line may not receive more than it
 * still owes (the default), `Infinity` for `true` and `"confirm"`, or the
 * tolerance in percent of the line's open quantity for a number.
 */
export function overReceipt(ctx: BlockSqlContext): number | undefined {
  const raw = ctx.option("overReceipt");

  if (raw === undefined || raw === false) {
    return undefined;
  }

  if (raw === true || raw === "confirm") {
    return Number.POSITIVE_INFINITY;
  }

  if (typeof raw !== "number" || !Number.isFinite(raw) || raw < 0) {
    throw new TypeError(
      'blocks.inventory.options.overReceipt must be a boolean, "confirm" or a tolerance in percent of at least 0',
    );
  }

  return raw;
}

/**
 * The check a received quantity keeps on the block's own lines table: between 0
 * and what the line ordered less what it canceled, or at least 0 with
 * `options.overReceipt`.
 */
export function receivedCheck(ctx: BlockSqlContext): string {
  const pl = columns(ctx, "purchaseOrderLines");

  return overReceipt(ctx) === undefined
    ? `${pl("received")} between 0 and ${pl("quantity")}${ctx.has("purchaseOrderLines", "quantityCanceled") ? ` - ${pl("quantityCanceled")}` : ""}`
    : `${pl("received")} >= 0`;
}

/** The statuses the block's own purchase orders table accepts. */
export function purchaseOrderStatuses(ctx: BlockSqlContext): string {
  return `'draft', 'ordered', 'partially_received', 'received', ${closedStatus(ctx) ? "'closed', " : ""}'cancelled'`;
}

/**
 * The data step that widens the status and received checks of the block's own
 * purchase order tables, and lets their location be null, when `options
 * .closedStatus`, `options.overReceipt` or `options.optionalPurchaseLocation`
 * is turned on over an install made without it. Each check keeps the name
 * Postgres gives a column check, so a repaired table and a new one match.
 */
export function purchaseOrderCheckRepairs(ctx: BlockSqlContext): string {
  if (
    ctx.mode === "custom" ||
    !ctx.hasTable("purchaseOrders") ||
    !ctx.hasTable("purchaseOrderLines")
  ) {
    return "";
  }

  const repairs: {
    readonly table: string;
    readonly column: string;
    readonly stale: string;
    readonly expression: string;
  }[] = [];

  if (closedStatus(ctx) && ctx.owns("purchaseOrders")) {
    const po = columns(ctx, "purchaseOrders");

    repairs.push({
      table: "purchaseOrders",
      column: ctx.colName("purchaseOrders", "status"),
      stale: "not like '%''closed''%'",
      expression: `${po("status")} in (${purchaseOrderStatuses(ctx)})`,
    });
  }

  if (overReceipt(ctx) !== undefined && ctx.owns("purchaseOrderLines")) {
    repairs.push({
      table: "purchaseOrderLines",
      column: ctx.colName("purchaseOrderLines", "received"),
      stale: "like '%<=%'",
      expression: receivedCheck(ctx),
    });
  }

  const location =
    optionalPurchaseLocation(ctx) && ctx.owns("purchaseOrders")
      ? [
          `alter table ${ctx.table("purchaseOrders")} alter column ${ctx.col("purchaseOrders", "location")} drop not null;`,
        ]
      : [];

  const checks = repairs.map((repair) => {
    const table = ctx.table(repair.table);
    const name = `${ctx.tableName(repair.table).name}_${repair.column}_check`;

    return `do $$
begin
  if exists (select 1 from pg_constraint where conrelid = ${sqlString(table)}::regclass
      and conname = ${sqlString(name)} and pg_get_constraintdef(oid) ${repair.stale}) then
    alter table ${table} drop constraint ${sqlIdent(name)};
    alter table ${table} add constraint ${sqlIdent(name)} check (${repair.expression});
  end if;
end;
$$;`;
  });

  return [...location, ...checks].join("\n");
}

/** The functions of `"unchecked"`, which only the app's own SQL calls. */
export const UNCHECKED_PURCHASE_FUNCTIONS = [
  "cancel_purchase_order_quantity_unchecked",
  "cancel_purchase_order_unchecked",
  "close_purchase_order_unchecked",
  "place_purchase_order_unchecked",
  "receive_purchase_order_unchecked",
  "upsert_purchase_order_unchecked",
] as const;

/** The purchase order functions of the block's contract. */
export function purchaseOrderContract(
  ctx: BlockSqlContext,
): readonly BlockSqlContractFunction[] {
  const mode = purchaseOrderMode(ctx);

  if (mode === undefined) {
    return [];
  }

  const purchase = (name: string): string =>
    mode === "unchecked" ? `${name}_unchecked` : name;

  return [
    {
      name: purchase("upsert_purchase_order"),
      args: [
        "{id}",
        "uuid",
        "uuid",
        "text",
        "text",
        "text",
        "timestamptz",
        "jsonb",
        "text",
        ...(ctx.has("purchaseOrders", "number") ? ["text"] : []),
        ...(ctx.has("purchaseOrders", "exchangeRate") ? ["numeric"] : []),
        ...extraFieldsArg(purchaseExtras(ctx, "purchaseOrders")).contract,
      ],
      returns: "jsonb",
    },
    ...(ctx.has("purchaseOrderLines", "quantityCanceled")
      ? [
          {
            name: purchase("cancel_purchase_order_quantity"),
            args: ["uuid", "jsonb"],
            returns: "jsonb",
          },
        ]
      : []),
    ...(ctx.hasTable("purchaseOrderTaxLines") &&
    ctx.has("purchaseOrderLines", "taxRateBps")
      ? [{ name: "purchase_order_tax_lines", args: ["uuid"], returns: "jsonb" }]
      : []),
    {
      name: purchase("place_purchase_order"),
      args: ["uuid"],
      returns: "boolean",
    },
    {
      name: purchase("receive_purchase_order"),
      args: ["uuid", "jsonb"],
      returns: "jsonb",
    },
    {
      name: purchase("cancel_purchase_order"),
      args: ["uuid"],
      returns: "boolean",
    },
    ...(closedStatus(ctx)
      ? [
          {
            name: purchase("close_purchase_order"),
            args: ["uuid"],
            returns: "boolean",
          },
        ]
      : []),
  ];
}
