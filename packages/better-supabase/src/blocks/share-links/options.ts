import type { BlockOptionsSchema } from "../options.ts";

import { blockOptions, option } from "../options.ts";

/** `blocks.share-links.options`. */
export type ShareLinksSqlOptions = {
  /**
   * `create_share_link` takes a `token_hash` the caller made (sha256 hex), and
   * `find_share_link(token_hash)` looks a live link up by it without counting a
   * use.
   */
  readonly tokenHash?: boolean;
  /**
   * `list_share_links` returns each link's tenant, subject, creator and
   * creation time, and takes `include_revoked`.
   */
  readonly fullRows?: boolean;
  /**
   * The one subject type your own per-user state table holds, such as
   * `file_node` for a `file_node_user_state` keyed by node and user. Map
   * `tables.state` to it and `columns.state.subjectType` to `null`; stars and
   * opens of another type are not stored. Map `columns.state.recordTenant` when
   * the table has a tenant column: the block fills it from the record's tenant
   * in `config.recordTypes`.
   */
  readonly stateSubjectType?: string;
};

export const shareLinksSqlOptions: BlockOptionsSchema<ShareLinksSqlOptions> =
  blockOptions<ShareLinksSqlOptions>({
    tokenHash: option.boolean({ default: false }),
    fullRows: option.boolean({ default: false }),
    stateSubjectType: option.string(),
  });
