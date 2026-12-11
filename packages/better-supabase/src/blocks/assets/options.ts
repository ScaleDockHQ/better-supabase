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
   * Status values the module's own assets table accepts next to `active`,
   * `maintenance` and `retired`, such as `pending` and `declined` for a review
   * flow. Only `retired` ends an asset's service.
   */
  readonly statuses?: readonly string[];
};

export const assetsSqlOptions: BlockOptionsSchema<AssetsSqlOptions> =
  blockOptions<AssetsSqlOptions>({
    postgis: option.boolean({ default: false }),
    owner: option.unknown<AssetOwnerOption>(),
    statuses: option.strings(),
  });
