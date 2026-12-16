import type { BlockSqlContext } from "../context.ts";

import { isRecord } from "../../core/guards.ts";
import { sqlIdent } from "../../core/template.ts";
import { quotedTable } from "../shared.ts";

/** `blocks.assets.options.owner`, checked. */
export interface AssetOwner {
  /** The owner's record type, such as `customer`. */
  readonly type: string;
  /** The quoted table the owner column references, when one is set. */
  readonly references?: string;
  /** The quoted tenant column of `references`, when one is set. */
  readonly tenant?: string;
  readonly idType: "uuid" | "text" | "bigint";
  /** The quoted display name column of `references`, when one is set. */
  readonly name?: string;
}

/** `blocks.assets.options.ownerAccess`, checked. */
export interface AssetOwnerAccess {
  /** The quoted function that returns the caller's owner ids. */
  readonly owners: string;
  readonly update: boolean;
  /** `own`: owners read only their own ownership periods; `all`: every period. */
  readonly history: "own" | "all";
}

const TYPE = /^[a-z][a-z0-9_-]{0,62}$/;
const IDENT = /^[a-z_][a-z0-9_$]{0,62}$/;
const ID_TYPES = ["uuid", "text", "bigint"] as const;

const isIdType = (value: unknown): value is AssetOwner["idType"] =>
  ID_TYPES.some((type) => type === value);

/**
 * The typed owner `blocks.assets.options.owner` turns on, or `undefined` while
 * it is unset and the owner stays a type and id pair.
 */
export function assetOwner(ctx: BlockSqlContext): AssetOwner | undefined {
  const value = ctx.option("owner");
  const at = "blocks.assets.options.owner";

  if (value === undefined) {
    return undefined;
  }

  if (!isRecord(value) || typeof value["type"] !== "string") {
    throw new TypeError(
      `${at} must be { type, references?, tenant?, idType?, name? }`,
    );
  }

  const type = value["type"];
  const references = value["references"];
  const tenant = value["tenant"];
  const idType = value["idType"] ?? "uuid";
  const name = value["name"];

  if (!TYPE.test(type)) {
    throw new TypeError(`${at}.type must be a lowercase record type`);
  }

  for (const key of Object.keys(value)) {
    if (!["type", "references", "tenant", "idType", "name"].includes(key)) {
      throw new TypeError(`${at}: unknown key "${key}"`);
    }
  }

  if (references !== undefined && typeof references !== "string") {
    throw new TypeError(`${at}.references must be "table" or "schema.table"`);
  }

  if (
    tenant !== undefined &&
    (typeof tenant !== "string" || !IDENT.test(tenant))
  ) {
    throw new TypeError(`${at}.tenant must be a column name`);
  }

  if (tenant !== undefined && references === undefined) {
    throw new TypeError(`${at}.tenant needs references`);
  }

  if (name !== undefined && (typeof name !== "string" || !IDENT.test(name))) {
    throw new TypeError(`${at}.name must be a column name`);
  }

  if (name !== undefined && references === undefined) {
    throw new TypeError(`${at}.name needs references`);
  }

  if (!isIdType(idType)) {
    throw new TypeError(`${at}.idType must be uuid, text or bigint`);
  }

  return {
    type,
    idType,
    ...(references === undefined
      ? {}
      : { references: quotedTable(references) }),
    ...(tenant === undefined ? {} : { tenant: sqlIdent(tenant) }),
    ...(name === undefined ? {} : { name: sqlIdent(name) }),
  };
}

const FUNCTION = /^[a-z_][a-z0-9_$]{0,62}\.[a-z_][a-z0-9_$]{0,62}$/;

/**
 * The owner access `blocks.assets.options.ownerAccess` turns on, or `undefined`
 * while it is unset. It needs the typed owner.
 */
export function assetOwnerAccess(
  ctx: BlockSqlContext,
): AssetOwnerAccess | undefined {
  const value = ctx.option("ownerAccess");
  const at = "blocks.assets.options.ownerAccess";

  if (value === undefined) {
    return undefined;
  }

  if (!isRecord(value) || typeof value["owners"] !== "string") {
    throw new TypeError(
      `${at} must be { owners: "schema.function", update?, history? }`,
    );
  }

  for (const key of Object.keys(value)) {
    if (!["owners", "update", "history"].includes(key)) {
      throw new TypeError(`${at}: unknown key "${key}"`);
    }
  }

  if (!FUNCTION.test(value["owners"])) {
    throw new TypeError(
      `${at}.owners must be a "schema.function" name in lowercase`,
    );
  }

  if (value["update"] !== undefined && typeof value["update"] !== "boolean") {
    throw new TypeError(`${at}.update must be a boolean`);
  }

  const history = value["history"] ?? "own";

  if (history !== "own" && history !== "all") {
    throw new TypeError(`${at}.history must be "own" or "all"`);
  }

  if (assetOwner(ctx) === undefined) {
    throw new TypeError(`${at} needs blocks.assets.options.owner`);
  }

  const [schema, fn] = value["owners"].split(".");

  return {
    owners: `${sqlIdent(schema!)}.${sqlIdent(fn!)}`,
    update: value["update"] === true,
    history,
  };
}

/**
 * Whether owners read only their own ownership periods: `ownerAccess` is set
 * and its `history` is `own` (the default).
 */
export function ownerReadsOwnPeriods(ctx: BlockSqlContext): boolean {
  return assetOwnerAccess(ctx)?.history === "own";
}

/**
 * Whether the period owner `owner` (a column or expression of any type, such as
 * the text `owner_id` of a period row) is one the caller acts for through
 * `ownerAccess.owners`; `false` without the option. Both sides compare as
 * text.
 */
export function ownsPeriod(ctx: BlockSqlContext, owner: string): string {
  const access = assetOwnerAccess(ctx);

  return access === undefined
    ? "false"
    : `(${owner} is not null and ${owner}::text = any(array(select o::text from ${access.owners}() o)))`;
}

/**
 * Whether the asset row `row` (or, with an empty `row`, the policy's own row)
 * belongs to an owner the caller acts for, through `ownerAccess.owners`;
 * `false` without the option.
 */
export function ownsAsset(ctx: BlockSqlContext, row: string): string {
  const access = assetOwnerAccess(ctx);

  if (access === undefined || !ctx.has("assets", "owner")) {
    return "false";
  }

  const column = `${row === "" ? "" : `${row}.`}${ctx.col("assets", "owner")}`;

  return `(${column} is not null and ${column} = any(array(select ${access.owners}())))`;
}

/**
 * The owner's display name for the id `id`, read from `owner.name` on the
 * referenced table, or `null` without it.
 */
export function ownerNameOf(owner: AssetOwner, id: string): string {
  return owner.name === undefined || owner.references === undefined
    ? "null"
    : `(select r.${owner.name}::text from ${owner.references} r where r.id = ${id})`;
}

/** The owner column's definition on the module's own assets table. */
export function ownerColumn(owner: AssetOwner, name: string): string {
  return `${name} ${owner.idType}${owner.references === undefined ? "" : ` references ${owner.references} (id) on delete set null`}`;
}
