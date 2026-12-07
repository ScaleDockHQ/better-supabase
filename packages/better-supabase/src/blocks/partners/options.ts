import type { BlockOptionsSchema } from "../options.ts";

import { blockOptions, option } from "../options.ts";

/** `blocks.partners.options`. */
export type PartnersSqlOptions = {
  /**
   * `schema.table.column` of the tenant id. Default: the organizations module's
   * id column.
   */
  readonly tenantKey?: unknown;
  /** Platform permission for assign and detach. Default `partners.assign`. */
  readonly assignPermission?: unknown;
  /** Role to permission keys, used when no provider resolves the partner scope. */
  readonly roles?: unknown;
  /** Overrides the default `partner.*` permission keys. */
  readonly permissions?: unknown;
  /** Without a provider, which roles may assign which role. */
  readonly assigns?: unknown;
  /**
   * The role only a platform permission may assign or remove. Default
   * `partner_owner`.
   */
  readonly ownerRole?: unknown;
};

export const partnersSqlOptions: BlockOptionsSchema<PartnersSqlOptions> =
  blockOptions<PartnersSqlOptions>({
    tenantKey: option.unknown(),
    assignPermission: option.unknown(),
    roles: option.unknown(),
    permissions: option.unknown(),
    assigns: option.unknown(),
    ownerRole: option.unknown(),
  });
