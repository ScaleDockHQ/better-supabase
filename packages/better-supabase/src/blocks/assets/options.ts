import type { BlockOptionsSchema } from "../options.ts";

import { blockOptions, option } from "../options.ts";

/**
 * `blocks.assets.options.owner`: one typed owner instead of the type and id
 * pair.
 */
export type AssetOwnerOption = {
  /**
   * The owner's record type, such as `customer`. `transfer` takes an owner of
   * this type only.
   */
  readonly type: string;
  /**
   * The table the owner column references with a foreign key, such as
   * `public.customers`. Its `id` column is the key. Without it the column has
   * no foreign key.
   */
  readonly references?: string;
  /**
   * The tenant column of `references`. With it, `transfer` refuses an owner of
   * another organization (`ASSETS_OWNER_NOT_FOUND`).
   */
  readonly tenant?: string;
  /** The type of the owner's id: `uuid` (default), `text` or `bigint`. */
  readonly idType?: "uuid" | "text" | "bigint";
  /**
   * The display name column of `references`, such as `name`. With it every
   * ownership period stores the owner's name when it opens (`owner_name`), and
   * deleting the owner keeps its periods with a null owner instead of deleting
   * them.
   */
  readonly name?: string;
};

/**
 * `blocks.assets.options.ownerAccess`: row-scoped access for the asset's owner,
 * such as a customer in a portal, without an organization-wide key.
 */
export type AssetOwnerAccessOption = {
  /**
   * A SQL function, such as `portal.customer_ids`, that returns the owner ids
   * the signed-in user acts for (`setof` the owner's id type). Its owners read
   * their assets and their ownership history.
   */
  readonly owners: string;
  /**
   * Owners may also call `update_asset` on their own assets, for the `name` and
   * `metadata` fields only. Default `false`.
   */
  readonly update?: boolean;
  /**
   * Which ownership periods an owner reads through this access: `own` (the
   * default) for only the periods in which it was the owner, or `all` for the
   * asset's whole history, former owners' names and notes included. Members
   * with the module's `read` key always read the whole history.
   */
  readonly history?: "own" | "all";
};

/**
 * Where an installed block's rows name the asset they are about. A string is a
 * column the app's table already has, such as `customer_asset_id`, which the
 * module reads and writes instead of adding `asset_id`; `null` leaves the link
 * out, so the module adds no column and `set_asset_link` refuses that target.
 * Unset, the module adds a nullable `asset_id` with a foreign key and an
 * index.
 */
export type AssetLinksOption = {
  readonly bookingResources?: string | null;
  readonly tasks?: string | null;
  readonly orderLines?: string | null;
  readonly invoiceLines?: string | null;
  readonly quoteLines?: string | null;
};

/**
 * `blocks.assets.options.lifecycle`: the status moves an asset may make, kept
 * by the state-machine block.
 */
export type AssetLifecycleOption = {
  /** The status a new asset starts in. Default `active`. */
  readonly initial?: string;
  /**
   * The statuses each status may move to, such as `{ for_sale: ["reserved",
   * "sold"] }`. The block's own moves stay allowed: `active` and `maintenance`
   * to each other, and any status to `retired`.
   */
  readonly transitions: Readonly<Record<string, readonly string[]>>;
};

/** `blocks.assets.options`. */
export type AssetsSqlOptions = {
  /**
   * Store points and areas as PostGIS geography (ADR 0066). Installs the
   * `postgis` extension. Default `false`: latitude and longitude only, with
   * haversine distances and no areas.
   */
  readonly postgis?: boolean;
  /**
   * The current owner as one typed column (`columns.assets.owner`, default
   * `owner_id`) with a foreign key, and every ownership period in
   * `asset_ownerships`. Unset, `transfer` writes the owner to the assignee type
   * and id pair and the history to `asset_assignments`, as before.
   */
  readonly owner?: AssetOwnerOption;
  /**
   * Lets the owner read its own assets (and, with `update`, rename them)
   * through a function the app supplies, so the module's `read`, `manage` and
   * `assign` keys stay organization-wide. Needs `owner`.
   */
  readonly ownerAccess?: AssetOwnerAccessOption;
  /**
   * Status values the module's own assets table accepts next to `active`,
   * `maintenance` and `retired`, such as `pending` and `declined` for a review
   * flow. Only `retired` ends an asset's service.
   */
  readonly statuses?: readonly string[];
  /**
   * Status moves checked by the state-machine block, which this installs: a
   * move outside them fails with `STATE_TRANSITION_INVALID`, and each move
   * writes a history row and records `status.changed` for the `asset` subject.
   * Every status it names is a built-in one or in `statuses`.
   */
  readonly lifecycle?: AssetLifecycleOption;
  /**
   * The link column on booking resources, work items and order, invoice and
   * quote lines, per target: an existing column of the app's table, or `null`
   * for none. Default: the module adds `asset_id` to each installed target.
   */
  readonly links?: AssetLinksOption;
  /** Enables asset custody tracking (B11). */
  readonly custody?: boolean;
  /** Enables asset hold calendar with exclusion constraints (H1). */
  readonly holds?: unknown;
  /** Transfer options for asset ownership transfers (B11). */
  readonly transfer?: unknown;
  /** Vehicle plate format options (B11). */
  readonly vehicles?: unknown;
};

export const assetsSqlOptions: BlockOptionsSchema<AssetsSqlOptions> =
  blockOptions<AssetsSqlOptions>({
    postgis: option.boolean({ default: false }),
    owner: option.unknown<AssetOwnerOption>(),
    ownerAccess: option.unknown<AssetOwnerAccessOption>(),
    statuses: option.strings(),
    lifecycle: option.unknown<AssetLifecycleOption>(),
    links: option.unknown<AssetLinksOption>(),
    custody: option.boolean({ default: false }),
    holds: option.unknown(),
    transfer: option.unknown(),
    vehicles: option.unknown(),
  });
